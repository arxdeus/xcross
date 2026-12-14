// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';

@internal
final class WindowsFileSystem
    implements
        HostFileSystemInterface,
        ExecutableAliasInterface,
        OpenFileDeletionPolicy {
  const WindowsFileSystem(this.paths);
  final HostPathsInterface paths;

  @override
  bool get canDeleteOpenFiles => false;

  @override
  File file(String path) => File(paths.ioPath(path));
  @override
  Directory directory(String path) => Directory(paths.ioPath(path));
  @override
  Link link(String path) => Link(paths.ioPath(path));

  // Windows App Execution Aliases (such as winget.exe under
  // %LOCALAPPDATA%\Microsoft\WindowsApps) are reparse points that Dart's
  // File.existsSync() cannot follow, though Link.existsSync() sees them.
  // Restrict to .exe entries directly inside Microsoft\WindowsApps so
  // directory junctions, non-.exe links, and unrelated dangling links are
  // never treated as tools. Skip python/python3, which default to Microsoft
  // Store redirect stubs when no Store Python is installed.
  @override
  bool isExecutableAlias(String path) {
    final context = paths.context;
    final normalized = context.normalize(context.absolute(path));
    if (context.extension(normalized).toLowerCase() != '.exe') return false;
    final parent = context.dirname(normalized);
    if (context.basename(parent).toLowerCase() != 'windowsapps') return false;
    final grandParent = context.dirname(parent);
    if (context.basename(grandParent).toLowerCase() != 'microsoft') {
      return false;
    }
    final name = context.basenameWithoutExtension(normalized).toLowerCase();
    if (name == 'python' || name == 'python3') return false;
    return link(path).existsSync();
  }

  @override
  void makeExecutable(String path) {}
  @override
  void setPermissions(String path, int mode) {}
  @override
  Future<void> createArchiveLink(String destination, String target) async {
    final source = paths.context.isAbsolute(target)
        ? target
        : paths.context.join(paths.context.dirname(destination), target);
    await _copy(source, destination, <String>{});
  }

  Future<String> _canonicalDestination(String destination) async {
    var parent = destination;
    final suffix = <String>[];
    while (FileSystemEntity.typeSync(paths.ioPath(parent)) ==
        FileSystemEntityType.notFound) {
      suffix.insert(0, paths.context.basename(parent));
      final next = paths.context.dirname(parent);
      if (next == parent) {
        throw FileSystemException(
          'Archive link parent does not exist',
          destination,
        );
      }
      parent = next;
    }
    final canonical = await directory(parent).resolveSymbolicLinks();
    return paths.context.joinAll([canonical, ...suffix]);
  }

  Future<void> _copy(
    String source,
    String destination,
    Set<String> ancestors,
  ) async {
    final type = FileSystemEntity.typeSync(paths.ioPath(source));
    if (type == FileSystemEntityType.file) {
      await file(destination).parent.create(recursive: true);
      await file(source).copy(paths.ioPath(destination));
      return;
    }
    if (type != FileSystemEntityType.directory) {
      throw FileSystemException('Archive link target does not exist', source);
    }
    final canonical = await directory(source).resolveSymbolicLinks();
    final canonicalDestination = await _canonicalDestination(destination);
    final sourceKey = paths.pathKey(canonical);
    final destinationKey = paths.pathKey(canonicalDestination);
    if (sourceKey == destinationKey ||
        paths.context.isWithin(sourceKey, destinationKey)) {
      throw FileSystemException(
        'Archive link destination is inside its target',
        destination,
      );
    }
    if (!ancestors.add(canonical)) {
      throw FileSystemException('Archive link cycle', source);
    }
    try {
      await directory(destination).create(recursive: true);
      await for (final child in directory(source).list(followLinks: false)) {
        await _copy(
          child.path,
          paths.context.join(destination, paths.context.basename(child.path)),
          ancestors,
        );
      }
    } finally {
      ancestors.remove(canonical);
    }
  }
}
