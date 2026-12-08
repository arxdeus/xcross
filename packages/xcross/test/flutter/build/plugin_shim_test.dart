import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/shared/errors/errors.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/plugin_shim_command.dart';
import 'package:xcross/src/shared/flutter/build/package_swift_draft.dart';
import 'package:xcross/src/shared/flutter/build/podspec.dart';

const _podspec = '''
Pod::Spec.new do |s|
  s.name = 'legacy_maps'
  s.version = '0.0.1'
  s.source_files = 'Classes/**/*'
  s.public_header_files = 'Classes/**/*.h'
  s.dependency 'Flutter'
  s.dependency 'GoogleMaps', '~> 8.4'
  s.dependency 'SomeVendorSDK', '~> 2.1'
  s.frameworks = 'CoreLocation'
  s.libraries = 'z'
  s.ios.deployment_target = '12.0'
end
''';

const _mixedPodspec = '''
Pod::Spec.new do |spec|
  spec.name = "old_swift_plugin"
  spec.version = "1.2.0"
  spec.source_files = ['Classes/**/*.{h,m}', 'Classes/**/*.swift']
  spec.dependency "Flutter"
  spec.dependency "PusherSwift", ">= 10.1"
  spec.ios.deployment_target = "11.0"
end
''';

void main() {
  test('podspec parser and draft keep known packages and review notes', () {
    final spec = Podspec.parse(_podspec);
    expect(spec.name, 'legacy_maps');
    expect(spec.version, '0.0.1');
    expect(spec.dependencies.map((dependency) => dependency.name), [
      'Flutter',
      'GoogleMaps',
      'SomeVendorSDK',
    ]);

    final draft = draftPackageSwift(
      plugin: 'legacy_maps',
      spec: spec,
      files: const ['Classes/LegacyMapsPlugin.h', 'Classes/LegacyMapsPlugin.m'],
      pluginVersion: '0.0.1',
    );
    expect(draft.text, contains('platforms: [.iOS("12.0")]'));
    expect(draft.text, contains('https://github.com/googlemaps/ios-maps-sdk'));
    expect(draft.text, contains('path: "Classes"'));
    expect(draft.text, contains('.linkedFramework("CoreLocation")'));
    expect(draft.text, contains('.linkedLibrary("z")'));
    expect(draft.notes.join('\n'), contains('SomeVendorSDK'));
  });

  test('mixed Swift and Objective-C sources become separate targets', () {
    final draft = draftPackageSwift(
      plugin: 'old_swift_plugin',
      spec: Podspec.parse(_mixedPodspec),
      files: const [
        'Classes/OldPlugin.h',
        'Classes/OldPlugin.m',
        'Classes/OldPlugin.swift',
      ],
    );
    expect(draft.text, contains('name: "old_swift_plugin_swift"'));
    expect(draft.text, contains('OldPlugin.swift'));
    expect(draft.text, contains('OldPlugin.m'));
    expect(draft.text, contains('pusher-websocket-swift'));
    expect(draft.text, contains('from: "10.1.0"'));
    expect(draft.notes.join('\n'), contains('@import old_swift_plugin_swift;'));
  });

  test(
    'shim writes a versioned override and protects existing files',
    () async {
      final fixture = ShimFixture();
      try {
        fixture.writePlugin('legacy_maps', _podspec);
        fixture.writeMetadata(['legacy_maps']);
        await fixture.run(['plugin', 'shim', 'legacy_maps']);

        final output = File(
          p.join(
            fixture.project,
            'xcross_overrides',
            'legacy_maps',
            '0.0.1',
            'Package.swift',
          ),
        );
        expect(output.existsSync(), isTrue);
        expect(output.readAsStringSync(), contains('DRAFT generated'));
        expect(fixture.output.join(), contains('Review before building:'));
        expect(fixture.output.join(), contains('SomeVendorSDK'));

        await expectLater(
          fixture.run(['plugin', 'shim', 'legacy_maps']),
          throwsA(
            isA<CliError>().having(
              (error) => error.message,
              'message',
              startsWith('[plugin.override_exists]'),
            ),
          ),
        );
        await fixture.run(['plugin', 'shim', 'legacy_maps', '--force']);
      } finally {
        fixture.dispose();
      }
    },
  );

  test('global mode writes under the selected home folder', () async {
    final fixture = ShimFixture();
    try {
      fixture.writePlugin('legacy_maps', _podspec);
      fixture.writeMetadata(['legacy_maps']);
      await fixture.run(['plugin', 'shim', 'legacy_maps', '--global']);
      expect(
        File(
          p.join(
            fixture.home,
            '.xcross',
            'overrides',
            'legacy_maps',
            '0.0.1',
            'Package.swift',
          ),
        ).existsSync(),
        isTrue,
      );
    } finally {
      fixture.dispose();
    }
  });

  test(
    'unknown plugins and missing project metadata report next steps',
    () async {
      final fixture = ShimFixture();
      try {
        fixture.writeMetadata(const []);
        await expectLater(
          fixture.run(['plugin', 'shim', 'unknown']),
          throwsA(
            isA<CliError>().having(
              (error) => error.message,
              'message',
              startsWith('[plugin.not_found]'),
            ),
          ),
        );
        await expectLater(
          fixture.run([
            'plugin',
            'shim',
            'legacy_maps',
            '--project',
            fixture.temp.path,
          ]),
          throwsA(
            isA<CliError>().having(
              (error) => error.message,
              'message',
              startsWith('[plugin.no_project]'),
            ),
          ),
        );
      } finally {
        fixture.dispose();
      }
    },
  );
}

@internal
final class ShimFixture {
  ShimFixture() {
    temp = Directory.systemTemp.createTempSync('xcross_plugin_shim_');
    project = p.join(temp.path, 'app');
    pub = p.join(temp.path, 'pub');
    home = p.join(temp.path, 'home');
    Directory(project).createSync(recursive: true);
    final host = LinuxHost(
      environment: {'HOME': home},
      currentDirectory: temp.path,
      paths: ShimTestPaths(temp.path),
    );
    runner = CommandRunner<void>('xcross', 'test')
      ..addCommand(
        PluginCommand(
          fileSystem: host.fileSystem,
          paths: host.paths.context,
          environment: host.environment.values,
          write: output.add,
        ),
      );
  }

  late final Directory temp;
  late final String project;
  late final String pub;
  late final String home;
  late final CommandRunner<void> runner;
  final output = <String>[];

  void writePlugin(String name, String podspec) {
    final root = p.join(pub, name);
    File(p.join(root, 'pubspec.yaml'))
      ..createSync(recursive: true)
      ..writeAsStringSync('name: $name\nversion: 0.0.1\n');
    File(p.join(root, 'ios', '$name.podspec'))
      ..createSync(recursive: true)
      ..writeAsStringSync(podspec);
    for (final file in [
      'Classes/LegacyMapsPlugin.h',
      'Classes/LegacyMapsPlugin.m',
    ]) {
      File(p.join(root, 'ios', file))
        ..createSync(recursive: true)
        ..writeAsStringSync('');
    }
  }

  void writeMetadata(List<String> names) {
    File(p.join(project, '.flutter-plugins-dependencies'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'plugins': {
            'ios': [
              for (final name in names)
                {'name': name, 'path': p.join(pub, name)},
            ],
          },
        }),
      );
  }

  Future<void> run(List<String> args) => runner.run(
    args.contains('--project') ? args : [...args, '--project', project],
  );

  void dispose() => temp.deleteSync(recursive: true);
}

@internal
final class ShimTestPaths implements HostPathsInterface {
  const ShimTestPaths(this.root);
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
