// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/file_system_inspection.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// Cross-platform materialized file and directory copy utilities that
/// dereference symbolic links safely for Apple bundles (including Windows hosts).
@internal
abstract final class AppleMaterializedCopy {
  /// Splits a possibly forward- or back-slashed relative path into segments so
  /// `paths.joinAll` creates valid host paths on Windows, Linux, and macOS.
  static List<String> splitMixedPath(String rawPath) => rawPath
      .split(RegExp(r'[/\\]+'))
      .where((segment) => segment.isNotEmpty)
      .toList();

  /// Recursively copies [sourceDir] into [destDir], materializing any symlinks
  /// into real files/directories so bundles work reliably on Windows hosts.
  static Future<void> copyDirectory(
    String sourceDir,
    String destDir, {
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    Log? log,
    void Function(String message)? warn,
    Set<String> visitedDirectories = const {},
  }) async {
    final resolvedDir = _resolveLinkTarget(
      sourceDir,
      fileSystem: fileSystem,
      paths: paths,
      log: log,
      warn: warn,
    );
    if (resolvedDir == null) return;

    final canonical = paths.normalize(resolvedDir);
    if (visitedDirectories.contains(canonical)) {
      _warn(log, warn, 'Skipping cyclic symlink directory: $sourceDir');
      return;
    }

    final src = fileSystem.directory(canonical);
    if (!src.existsSync()) return;

    fileSystem.directory(destDir).createSync(recursive: true);
    final nextVisited = {...visitedDirectories, canonical};

    final entries = src.listSync(followLinks: false).toList()
      ..sort(
        (a, b) => paths.basename(a.path).compareTo(paths.basename(b.path)),
      );
    for (final entry in entries) {
      final name = paths.basename(entry.path);
      final entryPath = paths.join(canonical, name);
      final targetPath = paths.join(destDir, name);
      final entityType = fileSystem.typeSync(entryPath, followLinks: false);

      if (entityType == FileSystemEntityType.link) {
        final target = _resolveLinkTarget(
          entryPath,
          fileSystem: fileSystem,
          paths: paths,
          log: log,
          warn: warn,
        );
        if (target == null) continue;
        final targetType = fileSystem.typeSync(target);
        if (targetType == FileSystemEntityType.directory) {
          await copyDirectory(
            target,
            targetPath,
            fileSystem: fileSystem,
            paths: paths,
            log: log,
            warn: warn,
            visitedDirectories: nextVisited,
          );
        } else if (targetType == FileSystemEntityType.file) {
          await copyFile(
            target,
            targetPath,
            fileSystem: fileSystem,
            paths: paths,
            log: log,
            warn: warn,
          );
        }
      } else if (entityType == FileSystemEntityType.directory) {
        await copyDirectory(
          entryPath,
          targetPath,
          fileSystem: fileSystem,
          paths: paths,
          log: log,
          warn: warn,
          visitedDirectories: nextVisited,
        );
      } else if (entityType == FileSystemEntityType.file) {
        await copyFile(
          entryPath,
          targetPath,
          fileSystem: fileSystem,
          paths: paths,
          log: log,
          warn: warn,
        );
      }
    }
  }

  /// Copies [sourcePath] to [destPath], dereferencing symlinks with cycle
  /// protection.
  static Future<void> copyFile(
    String sourcePath,
    String destPath, {
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    Log? log,
    void Function(String message)? warn,
  }) async {
    final resolved = _resolveLinkTarget(
      sourcePath,
      fileSystem: fileSystem,
      paths: paths,
      log: log,
      warn: warn,
    );
    if (resolved == null) return;
    final srcFile = fileSystem.file(resolved);
    if (!srcFile.existsSync()) return;

    final destFile = fileSystem.file(destPath);
    destFile.parent.createSync(recursive: true);
    final bytes = await srcFile.readAsBytes();
    await destFile.writeAsBytes(bytes, flush: true);
  }

  static String? _resolveLinkTarget(
    String path, {
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    Log? log,
    void Function(String message)? warn,
  }) {
    var current = path;
    final seen = <String>{};
    for (var depth = 0; depth < 32; depth++) {
      final type = fileSystem.typeSync(current, followLinks: false);
      if (type != FileSystemEntityType.link) {
        return current;
      }
      final normalized = paths.normalize(current);
      if (!seen.add(normalized)) {
        _warn(log, warn, 'Skipping cyclic symlink at $path');
        return null;
      }
      final rawTarget = fileSystem.link(current).targetSync();
      current = paths.isAbsolute(rawTarget)
          ? rawTarget
          : paths.normalize(paths.join(paths.dirname(current), rawTarget));
    }
    _warn(log, warn, 'Skipping deeply nested symlink chain at $path');
    return null;
  }

  static void _warn(Log? log, void Function(String message)? warn, String msg) {
    if (warn != null) {
      warn(msg);
    } else {
      log?.logWarn(msg);
    }
  }
}
