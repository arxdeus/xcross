// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/swiftpm/plugin_overlay.dart';

void main() {
  const public = '.headerSearchPath("include/demo/Public")';
  const private = '.headerSearchPath("include/demo/Private")';
  const target = '.target(name: "demo", cSettings: [$private, $public])';
  const scoped = 'publicHeadersPath: "include/demo/Public", ';
  late Directory root;
  late Directory headers;
  String normalize(String source) =>
      scopePluginPublicHeaders(source, root.path, FileSystemEntity.typeSync);
  setUp(() {
    root = Directory.systemTemp.createTempSync('plugin_headers');
    headers = Directory(
      p.join(root.path, 'Sources', 'demo', 'include', 'demo'),
    );
    for (final name in ['Public', 'Private']) {
      Directory(p.join(headers.path, name)).createSync(recursive: true);
    }
  });
  tearDown(() => root.deleteSync(recursive: true));
  test('scopes only real targets and retains both search paths on repeat', () {
    const prefix = '/* $target */ let example = #"$target"#\n';
    final explicit = target.replaceFirst(
      'cSettings',
      'path: "Sources/demo", /* ) */ cSettings',
    );
    final targets = '[$target, $explicit]';
    final expected =
        '$prefix${targets.replaceAll('cSettings', '${scoped}cSettings')}';
    expect(normalize('$prefix$targets'), expected);
    expect(normalize(expected), expected);
  });
  test('requires both siblings in the same target and respects overrides', () {
    for (final source in [
      '${target.replaceFirst(public, '')}, ${target.replaceFirst(private, '')}',
      target.replaceFirst(private, '/* $private */'),
      target.replaceFirst(public, '#"$public"#'),
      target.replaceFirst('demo/Private', 'other/Private'),
      target.replaceFirst('cSettings', 'publicHeadersPath: chosen, cSettings'),
      target.replaceFirst('cSettings', 'path: computed, cSettings'),
      target.replaceAll('include/demo', 'include/../include/demo'),
      target.replaceFirst(
        'cSettings',
        'path: "Sources/../Sources/demo", cSettings',
      ),
    ]) {
      expect(normalize(source), source);
    }
  });
  for (final name in ['Private', 'Public']) {
    test('requires a real $name directory', () {
      final path = p.join(headers.path, name);
      Directory(path).deleteSync();
      expect(normalize(target), target);
      File(path).createSync();
      expect(normalize(target), target);
    });
  }
  test('rejects symlinked header directories', () {
    final path = p.join(headers.path, 'Private');
    Directory(path).deleteSync();
    Link(path).createSync(root.path);
    expect(normalize(target), target);
  }, skip: Platform.isWindows);
  test('preserves custom module maps', () {
    for (final dir in [
      headers.parent.path,
      headers.path,
      p.join(headers.path, 'Public'),
    ]) {
      final map = File(p.join(dir, 'module.modulemap'))..createSync();
      expect(normalize(target), target);
      map.deleteSync();
    }
  });
}
