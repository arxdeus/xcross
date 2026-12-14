// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_files.dart';
import 'package:xcross/src/shared/flutter/errors.dart';

import '../../support/test_file_system.dart';

void main() {
  const fs = IoFileSystem(longPathPrefix: true);
  late String root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('pod files ').path;
    for (final path in [
      'A.m',
      'A.h',
      'src/B.mm',
      'src/Test/T.m',
      'Assets.bundle/data.txt',
    ]) {
      File(
        p.joinAll([root, 'Classes', ...path.split('/')]),
      ).createSync(recursive: true);
    }
  });
  tearDown(() => Directory(root).deleteSync(recursive: true));

  test('matches braces, direct and nested files, and directory exclusions', () {
    expect(
      podFiles(
        fs,
        root,
        ['./Classes/**/*.{h,m,mm}', 'Classes/A.h'],
        exclude: ['Classes/src/Test'],
      ),
      [
        p.join('Classes', 'A.h'),
        p.join('Classes', 'A.m'),
        p.join('Classes', 'src', 'B.mm'),
      ],
    );
  });

  test('Ruby also expands singleton braces', () {
    expect(podFiles(fs, root, ['Classes/*.{m}']), [p.join('Classes', 'A.m')]);
  });

  test('expands directories once or preserves them as opaque resources', () {
    expect(podFiles(fs, root, ['Classes/*.bundle'], includeDirectories: true), [
      p.join('Classes', 'Assets.bundle'),
    ]);
    expect(podFiles(fs, root, ['Classes/*.bundle']), [
      p.join('Classes', 'Assets.bundle', 'data.txt'),
    ]);
  });

  test('rejects absolute and escaping patterns on either host', () {
    for (final pattern in ['../*', '/src', r'C:\src', r'Classes\..\..\*']) {
      expect(
        () => podFiles(fs, root, [pattern]),
        throwsA(isA<FlutterBuildError>()),
      );
    }
  });
}
