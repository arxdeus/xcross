// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/cli/project_command.dart';
import 'package:xcross/src/shared/flutter/project/pubspec_version.dart';

import '../apple/support/native_test_file_system.dart';

void main() {
  group('PubspecVersion', () {
    test('parses versions with optional build numbers', () {
      expect(PubspecVersion.parse('2.4.1+9')?.text, '2.4.1+9');
      expect(PubspecVersion.parse('1+2')?.text, '1+2');
      expect(PubspecVersion.parse('1.2.3.4'), isNull);
    });

    test('preserves pubspec formatting when writing', () {
      const source =
          'name: app\r\nversion: "1.2.3+4" # release\r\ndependencies:\r\n';
      expect(
        PubspecVersion.write(source, const PubspecVersion('2.0.0', 5)),
        'name: app\r\nversion: "2.0.0+5" # release\r\ndependencies:\r\n',
      );
    });

    test('bumps version parts and build', () {
      const version = PubspecVersion('1.2.3', 4);
      expect(version.bump(VersionPart.major).text, '2.0.0+5');
      expect(version.bump(VersionPart.minor).text, '1.3.0+5');
      expect(version.bump(VersionPart.patch).text, '1.2.4+5');
      expect(version.bump(VersionPart.build).text, '1.2.3+5');
    });
  });

  group('xcross project version', () {
    late Directory project;
    late File pubspec;
    late List<String> output;
    late CommandRunner<void> runner;

    setUp(() {
      project = Directory.systemTemp.createTempSync('xcross-project-version-');
      pubspec = File(p.join(project.path, 'pubspec.yaml'))
        ..writeAsStringSync('name: app\nversion: 1.2.3+4\n');
      output = [];
      runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          ProjectCommand(
            fileSystem: const NativeTestFileSystem(),
            paths: p.context,
            projectRoot: () => project.path,
            write: output.add,
          ),
        );
    });

    tearDown(() => project.deleteSync(recursive: true));

    test('displays the current version without writing', () async {
      final original = pubspec.readAsStringSync();
      await runner.run(['project', 'version']);
      expect(output.join(), contains('Version  1.2.3'));
      expect(pubspec.readAsStringSync(), original);
    });

    test('sets a version and build number', () async {
      await runner.run(['project', 'version', '2.0.0', '--build', '8']);
      expect(pubspec.readAsStringSync(), 'name: app\nversion: 2.0.0+8\n');
    });

    test('bumps patch and build and emits JSON', () async {
      await runner.run(['project', 'version', '--bump', 'patch', '--json']);
      expect(pubspec.readAsStringSync(), 'name: app\nversion: 1.2.4+5\n');
      expect(output.single, contains('"type":"project_version"'));
      expect(output.single, contains('"changed":true'));
    });
  });
}
