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
  Future<void> swap(Directory staging, String destination) async {
    switch (failurePolicy) {
      case SwapFailurePolicy.copyFallback:
        await _swapCopyFallback(staging, destination);
      case SwapFailurePolicy.restoreBackup:
        await _swapRestoreBackup(staging, destination);
    }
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

  Future<void> _swapRestoreBackup(Directory staging, String destination) async {
    final dest = fileSystem.directory(destination);
    final baseName = paths.basename(destination);
    final parentPath = paths.dirname(destination);
    Directory? backupContainer;
    String? backupTarget;
    var preserveBackup = false;
    try {
      if (dest.existsSync()) {
        final suffix = _random.nextInt(1 << 32).toRadixString(16);
        backupContainer = fileSystem.directory(
          paths.join(parentPath, '${_prefix(destination)}backup-$suffix'),
        );
        await backupContainer.create(recursive: true);
        backupTarget = paths.join(backupContainer.path, baseName);
        await _renameWithRetry(dest, backupTarget);
        preserveBackup = true;
      }
      try {
        await _renameWithRetry(staging, destination);
      } on Object catch (installError) {
        if (backupTarget != null &&
            fileSystem.directory(backupTarget).existsSync()) {
          try {
            await _renameWithRetry(
              fileSystem.directory(backupTarget),
              destination,
            );
            preserveBackup = false;
            await _deleteQuietly(backupContainer!);
          } on Object catch (restoreError) {
            throw XcrossError(
              'Failed to install staged app at $destination and failed to '
              'restore previous app. Previous app backup preserved at '
              '${backupContainer!.path}. Install error: $installError. '
              'Restore error: $restoreError',
            );
          }
        }
        rethrow;
      }
      preserveBackup = false;
      if (backupContainer != null) {
        await _deleteQuietly(backupContainer);
      }
    } finally {
      await discard(staging);
      if (!preserveBackup && backupContainer != null) {
        await _deleteQuietly(backupContainer);
      }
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
