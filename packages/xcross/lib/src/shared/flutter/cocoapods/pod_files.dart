// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:glob/glob.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/flutter/errors.dart';

/// Podspecs use slash-separated globs even on Windows. Match against entries
/// discovered under the pod, never by opening a path supplied by a spec.
/// Return host-relative paths, including a directory as a single unit when
/// staging opaque resources such as an asset catalog or XCFramework.
@internal
List<String> podFiles(
  HostFileSystemInterface fileSystem,
  String root,
  List<String> patterns, {
  List<String> exclude = const [],
  bool includeDirectories = false,
}) {
  if (patterns.isEmpty) return const [];
  Glob compile(String pattern) {
    final path = pattern.replaceAll(r'\', '/');
    if (path.isEmpty ||
        p.windows.rootPrefix(path).isNotEmpty ||
        path.split('/').contains('..')) {
      throw FlutterBuildError(
        'Invalid CocoaPods file pattern "$pattern" in $root.',
      );
    }
    try {
      // Ruby's **/ also matches zero directories. package:glob treats
      // the trailing separator literally unless we make it optional.
      // Single-element braces (e.g. OrderedSet's *.{swift}) are valid too.
      final normalized = p.posix
          .normalize(path)
          .replaceAllMapped(RegExp(r'\{([^,{}]+)\}'), (match) => match[1]!)
          .replaceAll('**/', '{,**/}');
      return Glob(normalized, context: p.posix);
    } on FormatException catch (error) {
      throw FlutterBuildError(
        'Invalid CocoaPods file pattern "$pattern" in $root: $error',
      );
    }
  }

  final includes = patterns.map(compile).toList();
  final excludes = exclude.map(compile).toList();
  final base = fileSystem.directory(root);
  final results = <String>[];
  void visit(Directory directory, {required bool selected}) {
    for (final entity in directory.listSync(followLinks: false)) {
      if (entity is Link || p.basename(entity.path).startsWith('.')) continue;
      final relative = p.relative(entity.path, from: base.path);
      final path = p.split(relative).join('/');
      if (excludes.any((glob) => glob.matches(path))) continue;
      final matches = selected || includes.any((glob) => glob.matches(path));
      if (entity is Directory && !(matches && includeDirectories)) {
        visit(entity, selected: matches);
      } else if (matches) {
        results.add(relative);
      }
    }
  }

  visit(base, selected: includes.any((glob) => glob.matches('.')));
  return results..sort();
}
