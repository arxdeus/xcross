// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

@internal
final class MappedFrontendFileSystem implements HostFileSystemInterface {
  MappedFrontendFileSystem(this.backingRoot, this.paths)
    : logicalRoot = '/frontend-${paths.basename(backingRoot)}';

  final String backingRoot;
  final String logicalRoot;
  final p.Context paths;
  final List<String> lookups = [];

  String map(String path) {
    lookups.add(path);
    final absolute = paths.absolute(path);
    if (absolute == logicalRoot) return backingRoot;
    if (!paths.isWithin(logicalRoot, absolute)) {
      throw StateError('outside selected namespace: $path');
    }
    return paths.join(backingRoot, paths.relative(absolute, from: logicalRoot));
  }

  @override
  File file(String path) => File(map(path));
  @override
  Directory directory(String path) => Directory(map(path));
  @override
  Link link(String path) => Link(map(path));
  @override
  void makeExecutable(String path) => throw UnsupportedError('unused');
  @override
  void setPermissions(String path, int mode) =>
      throw UnsupportedError('unused');
  @override
  Future<void> createArchiveLink(String destination, String target) =>
      throw UnsupportedError('unused');
}
