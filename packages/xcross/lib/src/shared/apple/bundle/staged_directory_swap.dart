// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:math';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';

/// Renames [source] to [destination]. Injectable so tests can simulate a
/// locked file (Windows antivirus or indexer).
@internal
typedef DirectoryRenamer =
    Future<void> Function(Directory source, String destination);

/// A sibling directory to publish alongside the primary directory. A null
/// source removes a stale sibling as part of the same transaction.
@internal
final class DirectoryCompanion {
  const DirectoryCompanion({required this.source, required this.destination});

  final String? source;
  final String destination;
}

/// How [StagedDirectorySwap.swap] handles persistent rename failures.
@internal
enum SwapFailurePolicy {
  /// Deletes any previous destination and copies the staged directory in when
  /// retries cannot overcome file locks.
  copyFallback,

  /// Preserves a `.backup-*` copy of an existing destination and attempts to
  /// restore it if installing the staged directory fails, throwing [XcrossError]
  /// containing the backup path if restoration also fails.
  restoreBackup,
}

/// Builds a directory next to its destination (same volume) and swaps it in
/// with a rename, so a finished bundle is never copied a second time and the
/// destination only changes once the new contents are complete.
@internal
final class StagedDirectorySwap {
  StagedDirectorySwap({
    required this.fileSystem,
    required this.paths,
    required this.copier,
    DirectoryRenamer? rename,
    this.retryDelays = const [
      Duration(milliseconds: 50),
      Duration(milliseconds: 200),
      Duration(milliseconds: 500),
      Duration(seconds: 1),
    ],
    this.failurePolicy = SwapFailurePolicy.copyFallback,
    Random? random,
  }) : _rename =
           rename ?? ((source, destination) => source.rename(destination)),
       _random = random ?? Random();

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final RecursiveDirectoryCopier copier;

  /// Pauses between rename attempts.
  final List<Duration> retryDelays;
  final SwapFailurePolicy failurePolicy;
  final DirectoryRenamer _rename;
  final Random _random;

  /// Prefix shared by staging and backup directories of [destination].
  String _prefix(String destination) => '.${paths.basename(destination)}.';

  /// Removes staging and backup directories a crashed earlier run left beside
  /// [destination], then creates a fresh staging container there and returns
  /// the not yet existing `<container>/<basename of destination>` to build in,
  /// so the staged directory keeps its real name (codesign, logs).
  Future<Directory> createStaging(String destination) async {
    final parent = fileSystem.directory(paths.dirname(destination));
    await parent.create(recursive: true);
    await cleanStale(destination);
    final suffix = _random.nextInt(1 << 32).toRadixString(16);
    final staging = fileSystem.directory(
      paths.join(parent.path, '${_prefix(destination)}staging-$suffix'),
    );
    await staging.create();
    return fileSystem.directory(
      paths.join(staging.path, paths.basename(destination)),
    );
  }

  /// Deletes `.<name>.staging-*`, `.<name>.old-*`, and `.<name>.backup-*`
  /// beside [destination].
  Future<void> cleanStale(String destination) async {
    final parent = fileSystem.directory(paths.dirname(destination));
    if (!parent.existsSync()) return;
    final prefix = _prefix(destination);
    await for (final entity in parent.list(followLinks: false)) {
      final name = paths.basename(entity.path);
      if (!name.startsWith(prefix)) continue;
      final rest = name.substring(prefix.length);
      if (!rest.startsWith('staging-') &&
          !rest.startsWith('old-') &&
          !rest.startsWith('backup-')) {
        continue;
      }
      await _deleteQuietly(entity);
    }
  }

  /// Deletes the container of a [staging] directory from [createStaging].
  Future<void> discard(Directory staging) =>
      _deleteQuietly(fileSystem.directory(paths.dirname(staging.path)));

  /// Moves [staging] (from [createStaging]) into place at [destination].
  Future<void> swap(
    Directory staging,
    String destination, {
    DirectoryCompanion? companion,
  }) {
    // Destructive copy fallback cannot roll back a paired publication.
    final paired =
        companion != null &&
        (companion.source != null ||
            fileSystem.directory(companion.destination).existsSync());
    if (paired || failurePolicy == SwapFailurePolicy.restoreBackup) {
      return _swapRestoreBackup(staging, destination, companion: companion);
    }
    return _swapCopyFallback(staging, destination);
  }

  Future<void> _swapCopyFallback(Directory staging, String destination) async {
    final dest = fileSystem.directory(destination);
    Directory? old;
    if (dest.existsSync()) {
      final oldPath = paths.join(
        paths.dirname(destination),
        '${_prefix(destination)}old-'
        '${_random.nextInt(1 << 32).toRadixString(16)}',
      );
      if (await _tryRename(dest, oldPath)) {
        old = fileSystem.directory(oldPath);
      } else {
        await dest.delete(recursive: true);
      }
    }
    if (!await _tryRename(staging, destination)) {
      await copier.copy(staging.path, destination);
    }
    await discard(staging);
    if (old != null) await _deleteQuietly(old);
  }

  Future<void> _swapRestoreBackup(
    Directory staging,
    String destination, {
    DirectoryCompanion? companion,
  }) async {
    final suffix = _random.nextInt(1 << 32).toRadixString(16);
    final backup = fileSystem.directory(
      paths.join(
        paths.dirname(destination),
        '${_prefix(destination)}backup-$suffix',
      ),
    );
    final undo = <Future<void> Function()>[];
    var preserveBackup = false;

    Future<void> move(String from, String to) async {
      await _renameWithRetry(fileSystem.directory(from), to);
      undo.add(() => _renameWithRetry(fileSystem.directory(to), from));
    }

    Future<void> install(String? source, String target) async {
      if (fileSystem.directory(target).existsSync()) {
        await backup.create(recursive: true);
        await move(target, paths.join(backup.path, paths.basename(target)));
      }
      if (source != null) await move(source, target);
    }

    try {
      // Publish the primary last so a companion failure never touches it.
      if (companion != null) {
        await install(companion.source, companion.destination);
      }
      await install(staging.path, destination);
    } on Object catch (installError) {
      final failures = <Object>[];
      for (final restore in undo.reversed) {
        try {
          await restore();
        } on Object catch (error) {
          failures.add(error);
        }
      }
      if (failures.isNotEmpty) {
        preserveBackup = true;
        throw XcrossError(
          'Failed to install $destination: $installError. '
          'Restore errors: $failures. Backup preserved at ${backup.path}.',
        );
      }
      rethrow;
    } finally {
      await discard(staging);
      if (!preserveBackup && backup.existsSync()) await _deleteQuietly(backup);
    }
  }

  Future<void> _renameWithRetry(Directory source, String destination) async {
    for (var attempt = 0; ; attempt++) {
      try {
        await _rename(source, destination);
        return;
      } on FileSystemException {
        if (attempt >= retryDelays.length) rethrow;
        await Future<void>.delayed(retryDelays[attempt]);
      }
    }
  }

  Future<bool> _tryRename(Directory source, String destination) async {
    try {
      await _renameWithRetry(source, destination);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  static Future<void> _deleteQuietly(FileSystemEntity entity) async {
    try {
      await entity.delete(recursive: true);
    } on FileSystemException {
      // A leftover is removed by the next run's cleanStale.
    }
  }
}
