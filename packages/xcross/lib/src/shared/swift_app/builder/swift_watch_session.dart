// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/file_system_inspection.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/config/project_settings.dart';
import 'package:xcross/src/shared/models/pack_result.dart';

/// Rebuilds the Swift/Xcode app when watched source, manifest, config, or
/// resource files change.
@internal
typedef SwiftRebuild = Future<PackResult> Function();

/// Runs the installed app against a target (simulator or device) and triggers
/// [onRestartRequested] whenever the user hits `r` or a watched file changes.
@internal
typedef SwiftRunSession =
    Future<void> Function({
      required PackResult pack,
      required Future<bool> Function() onRestartRequested,
    });

/// Host-neutral content-hash source watcher for Swift, ObjC, C/C++, Xcode
/// project/config/scheme/storyboard/xib/xcassets/xcstrings, SwiftPM manifest,
/// plist, and `xcross_project.yaml` files across Windows, Linux, and macOS.
@internal
final class SwiftSourceWatcher {
  SwiftSourceWatcher(
    this.projectRoot, {
    required this.fileSystem,
    required this.paths,
    List<String>? searchRoots,
  }) : _searchRoots = searchRoots == null
           ? null
           : List.unmodifiable(searchRoots);

  final String projectRoot;
  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final List<String>? _searchRoots;
  final Map<String, ({String path, int hash})> _hashes = {};

  /// Directory basenames skipped when scanning for watched inputs.
  static const skippedDirectories = <String>{
    '.build',
    '.dart_tool',
    '.git',
    '.swiftpm',
    '.xcross',
    'DerivedData',
    'Pods',
    'build',
    'xcuserdata',
  };

  static final Set<String> _skippedDirectoriesLower = {
    for (final dir in skippedDirectories) dir.toLowerCase(),
  };

  /// Exact filenames always watched regardless of extension.
  static const watchedFilenames = <String>{
    'Package.resolved',
    'Package.swift',
    'contents.xcworkspacedata',
    'project.pbxproj',
    ...ProjectSettings.projectFileNames,
  };

  static final Set<String> _watchedFilenamesLower = {
    for (final name in watchedFilenames) name.toLowerCase(),
  };

  /// File extensions monitored for rebuild decisions.
  static const watchedExtensions = <String>{
    '.c',
    '.cc',
    '.cpp',
    '.cxx',
    '.entitlements',
    '.h',
    '.hh',
    '.hpp',
    '.hxx',
    '.json',
    '.m',
    '.mm',
    '.modulemap',
    '.otf',
    '.pch',
    '.plist',
    '.png',
    '.storyboard',
    '.strings',
    '.stringsdict',
    '.swift',
    '.ttf',
    '.xcconfig',
    '.xcscheme',
    '.xcstrings',
    '.xib',
  };

  /// Returns sorted normalized paths of all watched files under [projectRoot]
  /// (or explicit `searchRoots`).
  List<String> sourceFiles() {
    final roots = _searchRoots ?? [projectRoot];
    final files = <String>[];
    final seen = <String>{};
    final visitedDirs = <String>{};

    for (final root in roots) {
      final normalized = paths.normalize(root);
      if (!fileSystem.directory(normalized).existsSync()) continue;
      _scanDirectory(
        normalized,
        files: files,
        seen: seen,
        visitedDirs: visitedDirs,
      );
    }

    files.sort();
    return files;
  }

  /// Captures the baseline content hashes of all watched files.
  void snapshot() {
    _hashes.clear();
    for (final path in sourceFiles()) {
      final hash = _hashFile(path);
      if (hash != null) {
        _hashes[paths.canonicalize(path)] = (path: path, hash: hash);
      }
    }
  }

  /// Compares current file contents against the last snapshot, updates the
  /// baseline, and returns sorted paths that were added, modified, or deleted.
  List<String> changedFiles() {
    final current = <String, ({String path, int hash})>{};
    for (final path in sourceFiles()) {
      final hash = _hashFile(path);
      if (hash != null) {
        current[paths.canonicalize(path)] = (path: path, hash: hash);
      }
    }

    final changed = <String, String>{};
    for (final entry in current.entries) {
      if (_hashes[entry.key]?.hash != entry.value.hash) {
        changed[entry.key] = entry.value.path;
      }
    }
    for (final oldEntry in _hashes.entries) {
      if (!current.containsKey(oldEntry.key)) {
        changed.putIfAbsent(oldEntry.key, () => oldEntry.value.path);
      }
    }

    _hashes
      ..clear()
      ..addAll(current);

    final result = changed.values.toList()..sort();
    return result;
  }

  /// Forces [pathsToInvalidate] to appear changed on the next [changedFiles]
  /// check (used after a failed rebuild so fixing or retrying still compiles).
  void invalidate(Iterable<String> pathsToInvalidate) {
    for (final rawPath in pathsToInvalidate) {
      final key = paths.canonicalize(rawPath);
      final existing = _hashes[key];
      _hashes[key] = (
        path: existing?.path ?? paths.normalize(rawPath),
        hash: -1,
      );
    }
  }

  void _scanDirectory(
    String logicalDir, {
    required List<String> files,
    required Set<String> seen,
    required Set<String> visitedDirs,
  }) {
    final directory = fileSystem.directory(logicalDir);
    if (!directory.existsSync()) return;
    final dirKey = _directoryVisitKey(directory, fallbackPath: logicalDir);
    if (!visitedDirs.add(dirKey)) return;

    final List<FileSystemEntity> entries;
    try {
      entries = directory.listSync(followLinks: false).toList()
        ..sort(
          (a, b) => paths.basename(a.path).compareTo(paths.basename(b.path)),
        );
    } on FileSystemException {
      return;
    }

    for (final entry in entries) {
      final name = paths.basename(entry.path);
      final childPath = paths.normalize(paths.join(logicalDir, name));
      final FileSystemEntityType type;
      try {
        type = fileSystem.typeSync(childPath, followLinks: false);
      } on FileSystemException {
        continue;
      }
      if (type == FileSystemEntityType.directory && entry is Directory) {
        if (_skippedDirectoriesLower.contains(name.toLowerCase())) continue;
        _scanDirectory(
          childPath,
          files: files,
          seen: seen,
          visitedDirs: visitedDirs,
        );
      } else if (type == FileSystemEntityType.file &&
          entry is File &&
          _isWatchedFile(name)) {
        if (seen.add(paths.canonicalize(childPath))) {
          files.add(childPath);
        }
      }
    }
  }

  String _directoryVisitKey(
    Directory directory, {
    required String fallbackPath,
  }) {
    try {
      return paths.canonicalize(directory.resolveSymbolicLinksSync());
    } on FileSystemException {
      return paths.canonicalize(fallbackPath);
    }
  }

  bool _isWatchedFile(String basename) {
    if (_watchedFilenamesLower.contains(basename.toLowerCase())) return true;
    final ext = paths.extension(basename).toLowerCase();
    return watchedExtensions.contains(ext);
  }

  int? _hashFile(String path) {
    try {
      final file = fileSystem.file(path);
      if (!file.existsSync()) return null;
      final bytes = file.readAsBytesSync();
      return _fnv1a64(bytes);
    } on FileSystemException {
      return null;
    }
  }

  int _fnv1a64(Uint8List bytes) {
    var hash = 0x811c9dc5;
    for (var i = 0; i < bytes.length; i++) {
      hash ^= bytes[i];
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }
    return (hash << 20) ^ bytes.length;
  }
}

/// Drives the edit-or-`r` -> rebuild -> re-sign -> reinstall -> relaunch loop
/// for native Xcode and SwiftPM iOS apps on Windows, Linux, and macOS.
@internal
final class SwiftWatchSession {
  const SwiftWatchSession({
    required this.watcher,
    required this.log,
    required this.rebuild,
    required this.runSession,
  });

  final SwiftSourceWatcher watcher;
  final Log log;
  final SwiftRebuild rebuild;
  final SwiftRunSession runSession;

  /// Runs [initialPack] and keeps relaunching across edit/restart requests
  /// until [runSession] exits without requesting another restart.
  Future<void> run(PackResult initialPack) async {
    watcher.snapshot();
    var current = initialPack;
    var restartRequested = false;
    do {
      restartRequested = false;
      await runSession(
        pack: current,
        onRestartRequested: () async {
          final rebuilt = await _rebuildIfChanged();
          if (rebuilt == null) return false;
          current = rebuilt;
          restartRequested = true;
          return true;
        },
      );
    } while (restartRequested);
  }

  Future<PackResult?> _rebuildIfChanged() async {
    final changed = watcher.changedFiles();
    if (changed.isEmpty) {
      log.logInfo('No source changes ${log.dim('- app left running')}');
      return null;
    }
    log.logInfo(
      'Changed',
      '${changed.length} file${changed.length == 1 ? '' : 's'} '
          '${log.dim('- rebuilding')}',
    );
    try {
      return await rebuild();
    } on Object catch (error) {
      log.logError('Rebuild failed: $error');
      watcher.invalidate(changed);
      return null;
    }
  }
}
