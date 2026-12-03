// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/errors/errors.dart'; // studio: 050
import 'package:xcross/src/shared/update/internal/swap_entry.dart';
import 'package:xcross/src/shared/update/update_host_policy.dart';

/// Replaces installed files as one rollback-able unit.
///
/// Every replacement lands through a rename *inside* the destination
/// directory, so it is atomic and never crosses a filesystem boundary. The
/// previous file is renamed aside instead of being overwritten: that is the
/// only way to replace a running executable or a loaded DLL on Windows, and it
/// doubles as the rollback copy on every platform.
@internal
final class FileSwap {
  FileSwap({required this.operations, required this.log});

  final FileSwapOperations operations;
  final Log log;

  final _done = <SwapEntry>[];

  /// Files replaced so far, oldest first.
  List<SwapEntry> get entries => List.unmodifiable(_done);

  /// Marker shared by every parked file, so a later run can recognise and
  /// collect the ones Windows refused to delete while they were mapped.
  static const backupMarker = '.old-';

  /// Marker for a file staged in the destination directory but not yet moved
  /// onto its target.
  static const incomingMarker = '.new-';

  /// Copies [source] over [target], parking whatever was there.
  Future<void> replace({required String source, required String target}) async {
    final incoming = _sibling(target, '$incomingMarker$pid');
    await _copy(source, incoming);

    String? backup;
    try {
      if (await operations.exists(target)) {
        backup = _sibling(target, '$backupMarker$pid');
        await _move(target, backup);
      }
      try {
        await _move(incoming, target);
      } on Object {
        if (backup != null) await _move(backup, target);
        rethrow;
      }
    } on Object {
      // The staged copy is dead weight the sweep would otherwise inherit, and
      // in a root-owned install directory the user cannot remove it by hand.
      await _tryDelete(incoming);
      rethrow;
    }
    _done.add(SwapEntry(target: target, backup: backup));
  }

  static String _sibling(String target, String suffix) =>
      p.join(p.dirname(target), '.${p.basename(target)}$suffix');

  // studio: 050 — the simulator payload `libexec/sim` is replaced as one
  // folder (P7-S-1, P7-S-10): the new copy is staged next to it, the old one
  // renamed aside, the new one renamed in. Measured on Windows 11 (pack1):
  // the folder of a running simulator CAN be renamed (its programs are
  // mapped with delete sharing); the running session keeps its old files
  // and the parked folder is left for the sweep of a later run. Windows
  // refuses only while a file inside is open without delete sharing; then
  // the update stops before anything else was touched (callers swap the
  // folder first).
  bool get supportsTrees => operations is TreeSwapOperations;

  TreeSwapOperations _trees(String target) {
    final trees = operations;
    if (trees is! TreeSwapOperations) {
      throw XcrossError(
        'this installation cannot take a simulator payload ($target)',
      );
    }
    return trees as TreeSwapOperations;
  }

  /// Replaces the folder [target] with a copy of [source].
  Future<void> replaceTree({
    required String source,
    required String target,
  }) async {
    final trees = _trees(target);
    final incoming = _sibling(target, '$incomingMarker$pid');
    if (await trees.treeExists(incoming)) await trees.deleteTree(incoming);
    await trees.copyTree(source, incoming);
    String? backup;
    try {
      if (await trees.treeExists(target)) {
        backup = _sibling(target, '$backupMarker$pid');
        await _parkTree(trees, target, backup);
      }
      try {
        await trees.moveTree(incoming, target);
      } on Object {
        if (backup != null) await trees.moveTree(backup, target);
        rethrow;
      }
    } on Object {
      await _tryDeleteTree(trees, incoming);
      rethrow;
    }
    _done.add(SwapEntry(target: target, backup: backup, tree: true));
  }

  /// Removes the folder [target] (a new release without a simulator: an old
  /// payload must not stay behind with a newer engine). Restored on rollback.
  Future<void> removeTree(String target) async {
    final trees = _trees(target);
    if (!await trees.treeExists(target)) return;
    final backup = _sibling(target, '$backupMarker$pid');
    await _parkTree(trees, target, backup);
    _done.add(SwapEntry(target: target, backup: backup, tree: true));
  }

  Future<void> _parkTree(
    TreeSwapOperations trees,
    String target,
    String backup,
  ) async {
    try {
      await trees.moveTree(target, backup);
    } on FileSystemException catch (error) {
      throw XcrossError(
        'a file of the simulator in $target is in use '
        '(${error.osError?.message ?? error.message}).\n'
        'Close the simulator window (Stop in Studio), then run the update '
        'again.',
      );
    }
  }

  Future<bool> _tryDeleteTree(TreeSwapOperations trees, String path) async {
    try {
      if (await trees.treeExists(path)) await trees.deleteTree(path);
      return true;
    } on Object {
      return false;
    }
  }

  Future<void> _rollbackTree(SwapEntry entry) async {
    final trees = _trees(entry.target);
    if (await trees.treeExists(entry.target)) {
      final failed = _sibling(entry.target, '$backupMarker$pid-failed');
      if (await trees.treeExists(failed)) await trees.deleteTree(failed);
      await trees.moveTree(entry.target, failed);
      await _tryDeleteTree(trees, failed);
    }
    final backup = entry.backup;
    if (backup != null) await trees.moveTree(backup, entry.target);
  }

  /// Restores every replaced file, newest first.
  ///
  /// Reports rather than throws: a rollback runs while another failure is
  /// already propagating, and losing that original error would hide the cause.
  Future<void> rollback() async {
    for (final entry in _done.reversed) {
      try {
        if (entry.tree) {
          await _rollbackTree(entry); // studio: 050
          continue;
        }
        final backup = entry.backup;
        if (backup == null) {
          // Nothing was there before, so restoring means removing what this
          // run added.
          await _tryDelete(entry.target);
          continue;
        }
        if (!await operations.exists(backup)) {
          log.logWarn(
            'could not restore ${entry.target}: backup $backup is missing',
          );
          continue;
        }
        // Windows refuses to replace a file the verification child may still
        // have mapped, but it always allows renaming it away first.
        await _tryMoveAside(entry.target);
        await _move(backup, entry.target);
      } on Object catch (e) {
        log.logWarn('could not restore ${entry.target}: $e');
      }
    }
    _done.clear();
  }

  Future<void> _tryMoveAside(String target) async {
    if (!await operations.exists(target)) return;
    try {
      await _move(target, _sibling(target, '$backupMarker$pid-failed'));
    } on Object {
      log.logTrace('could not park the failed $target');
    }
  }

  /// Drops the parked files once the swap is known good.
  ///
  /// Deleting one fails on Windows while this process still has it mapped;
  /// [sweepStaleBackups] finishes the job on a later run.
  Future<void> discardBackups() async {
    for (final entry in _done) {
      final backup = entry.backup;
      if (backup == null) continue;
      if (entry.tree) {
        // studio: 050 — a folder still mapped by a closing program is left
        // for the sweep of a later run.
        if (!await _tryDeleteTree(_trees(entry.target), backup)) {
          log.logTrace('leaving $backup for a later sweep');
        }
        continue;
      }
      if (!await _tryDelete(backup)) {
        log.logTrace('leaving $backup for a later sweep');
      }
    }
  }

  Future<bool> _tryDelete(String path) async {
    try {
      await _delete(path);
      return true;
    } on Object {
      return false;
    }
  }

  Future<void> _copy(String source, String target) =>
      operations.copy(source, target);
  Future<void> _move(String source, String target) =>
      operations.move(source, target);
  Future<void> _delete(String path) => operations.delete(path);
}

@internal
final class StaleBackupCleaner {
  const StaleBackupCleaner({required this.fileSystem, required this.paths});

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  /// A parked file younger than this may belong to an update still running in
  /// another process, whose rollback would break if it disappeared.
  static const _minimumAge = Duration(minutes: 10);

  /// Best-effort removal of leftovers a previous update could not delete.
  void sweep(Iterable<String> directories) {
    final now = DateTime.now();
    for (final directory in directories.toSet()) {
      try {
        for (final file
            in fileSystem.directory(directory).listSync().whereType<File>()) {
          if (!_leftover.hasMatch(paths.basename(file.path))) continue;
          try {
            if (now.difference(file.lastModifiedSync()) < _minimumAge) continue;
            file.deleteSync();
          } on FileSystemException {
            // Still held by another process; try again next time.
          }
        }
      } on FileSystemException {
        // An unreadable install directory is not this command's problem.
      }
    }
  }

  // studio: 050 — parked or half-staged simulator folders in libexec/.
  void sweepTrees(Iterable<String> directories) {
    final now = DateTime.now();
    for (final directory in directories.toSet()) {
      try {
        for (final folder
            in fileSystem
                .directory(directory)
                .listSync()
                .whereType<Directory>()) {
          // Only the simulator folder's own parked names: libexec/ may be a
          // shared prefix (/usr/local/libexec) holding other tools' folders.
          if (!_leftoverSim.hasMatch(paths.basename(folder.path))) continue;
          try {
            if (now.difference(folder.statSync().modified) < _minimumAge) {
              continue;
            }
            folder.deleteSync(recursive: true);
          } on FileSystemException {
            // Still held by another process; try again next time.
          }
        }
      } on FileSystemException {
        // No libexec/ here, or unreadable: not this command's problem.
      }
    }
  }

  static final _leftoverSim = RegExp(
    '^\\.sim(?:${RegExp.escape(FileSwap.backupMarker)}|'
    '${RegExp.escape(FileSwap.incomingMarker)})[0-9]+(?:-failed)?\$',
  );

  /// Anchored so it only ever matches the names [_sibling] generates: a
  /// `contains` test would also match unrelated files such as
  /// `libfoo.so.old-2024` sitting in a shared `/usr/local/lib`.
  static final _leftover = RegExp(
    '^\\..+(?:${RegExp.escape(FileSwap.backupMarker)}|'
    '${RegExp.escape(FileSwap.incomingMarker)})[0-9]+(?:-failed)?\$',
  );
}
