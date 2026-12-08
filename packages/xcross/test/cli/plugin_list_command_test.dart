// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/plugin_list_command.dart';

void main() {
  late Directory temp;
  late String project;
  late String pubCache;
  late List<String> output;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('xcross_plugin_list_');
    project = p.join(temp.path, 'app');
    Directory(project).createSync(recursive: true);
    pubCache = p.join(temp.path, 'pub-cache');
    output = [];
  });
  tearDown(() => temp.deleteSync(recursive: true));

  void write(String path, String content) {
    File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  String plugin(
    String name, {
    String? version = '1.2.3',
    String kind = 'podspec',
  }) {
    final root = p.join(pubCache, name);
    Directory(root).createSync(recursive: true);
    write(p.join(root, 'pubspec.yaml'), 'name: $name\nversion: $version\n');
    if (kind == 'swiftpm') {
      write(p.join(root, 'ios', name, 'Package.swift'), '// package');
    } else if (kind == 'podspec') {
      write(p.join(root, 'ios', '$name.podspec'), 'Pod::Spec.new');
    }
    return root;
  }

  void writeMetadata(Map<String, String> entries) => write(
    p.join(project, '.flutter-plugins-dependencies'),
    jsonEncode({
      'plugins': {
        'ios': [
          for (final entry in entries.entries)
            {'name': entry.key, 'path': entry.value},
        ],
      },
    }),
  );

  CommandRunner<void> runner() =>
      CommandRunner<void>('xcross', 'test')..addCommand(
        PluginCommand(
          fileSystem: LinuxHost(
            currentDirectory: temp.path,
            paths: AbsoluteTestPaths(temp.path),
          ).fileSystem,
          paths: p.Context(style: p.Style.windows, current: temp.path),
          environment: LinuxHost(
            environment: {'HOME': p.join(temp.path, 'home')},
          ).environment.values,
          write: output.add,
        ),
      );

  test(
    'lists SwiftPM, podspec-only, override, and source-free plugins',
    () async {
      final roots = {
        'swift_plugin': plugin('swift_plugin', kind: 'swiftpm'),
        'legacy_plugin': plugin('legacy_plugin'),
        'plain_plugin': plugin('plain_plugin', kind: 'none'),
        'overridden_plugin': plugin('overridden_plugin'),
      };
      write(
        p.join(
          project,
          'xcross_overrides',
          'overridden_plugin',
          '1.2.3',
          'Package.swift',
        ),
        '// override',
      );
      writeMetadata(roots);

      await runner().run(['plugin', 'list', '--project', project]);

      expect(output.single, contains('✖ legacy_plugin 1.2.3  (podspec only)'));
      expect(output.single, contains('✔ overridden_plugin 1.2.3  (override)'));
      expect(output.single, contains('✔ plain_plugin 1.2.3  (no iOS code)'));
      expect(output.single, contains('✔ swift_plugin 1.2.3  (swiftpm)'));
      expect(output.single, contains('Create an override'));
    },
  );

  test('reports an empty iOS plugin list', () async {
    writeMetadata(const {});
    await runner().run(['plugin', 'list', '--project', project]);
    expect(output.single, 'No iOS plugins.\n');
  });

  test('missing Flutter metadata gives a next step', () async {
    await expectLater(
      runner().run(['plugin', 'list', '--project', project]),
      throwsA(
        isA<Exception>().having(
          (error) => error.toString(),
          'message',
          allOf(contains('[plugin.no_project]'), contains('flutter pub get')),
        ),
      ),
    );
  });
}

@internal
final class AbsoluteTestPaths implements HostPathsInterface {
  const AbsoluteTestPaths(this.root);
  final String root;

  @override
  p.Context get context => p.Context(style: p.Style.windows, current: root);
  @override
  String get configRoot => root;
  @override
  String get cacheRoot => root;
  @override
  String get temporaryRoot => root;
  @override
  String ioPath(String path) =>
      context.isAbsolute(path) ? path : context.join(root, path);
  @override
  String executableName(String name, {String extension = '.exe'}) => name;
  @override
  String pathKey(String path) => context.normalize(context.absolute(path));
  @override
  String toolNameKey(String name) => name;
}
