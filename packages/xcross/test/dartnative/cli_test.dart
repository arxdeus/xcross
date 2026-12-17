// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/dartnative_command.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/cli/basic/inspect_project_command.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/models/pack_result.dart';

import '../cli/doctor_environment_checks_test.dart';
import '../cli/runtime_fixture.dart';

void main() {
  for (final commandName in ['dn', 'flutter']) {
    test(
      '$commandName build rejects positional entry points before I/O',
      () async {
        final runner = XcrossCli.buildRunner(
          testApplication(),
          configTerminal: TestTerminal(),
        );
        await expectLater(
          runner.run([
            commandName,
            'build',
            '--target-platform',
            'simulator',
            '--no-pub',
            'lib/alternate.dart',
          ]),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              allOf(contains('lib/alternate.dart'), contains('--target')),
            ),
          ),
        );
      },
    );
  }

  test('dn registers build and run with matching Flutter parsers', () {
    final runner = XcrossCli.buildRunner(
      testApplication(),
      configTerminal: TestTerminal(),
    );
    expect(runner.commands, isNot(contains('dartnative')));
    final parent = runner.commands['dn']!;
    expect(parent.subcommands.keys, unorderedEquals(['build', 'run']));
    final run = parent.subcommands['run']!;
    expect(run, isA<DartNativeRunCommand>());
    expect(
      run.argParser.options.keys,
      runner.commands['flutter']!.subcommands['run']!.argParser.options.keys,
    );
    final defaults = run.argParser.parse([]);
    expect(defaults.option('device-connection'), 'both');
    expect(defaults.option('target'), 'lib/main.dart');
    expect(defaults.flag('pub'), isTrue);
    expect(
      () => run.argParser.parse(['--device-connection=invalid']),
      throwsFormatException,
    );
    final build = parent.subcommands['build']!;
    expect(build, isA<DartNativeBuildCommand>());
    expect(
      build.argParser.options.keys,
      runner.commands['flutter']!.subcommands['build']!.argParser.options.keys,
    );
    final args = runner.argParser
        .parse(['dn', 'build', '--release', '--ipa', '--sign'])
        .command!
        .command!;
    expect(args.flag('ipa'), isTrue);
    expect(args.flag('sign'), isTrue);
  });

  test('dn run rejects positional targets before reading defines', () async {
    final runner = XcrossCli.buildRunner(
      testApplication(),
      configTerminal: TestTerminal(),
    );
    await expectLater(
      runner.run([
        'dn',
        'run',
        'lib/other.dart',
        '--dart-define-from-file=missing.json',
      ]),
      throwsA(
        isA<UsageException>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('Unexpected arguments: lib/other.dart'),
            contains('--target'),
          ),
        ),
      ),
    );
  });

  for (final buildMode in [
    FlutterBuildMode.profile,
    FlutterBuildMode.release,
  ]) {
    test(
      'dn run --${buildMode.name} prechecks and launches AOT without hot reload',
      () async {
        final application = testApplication();
        final profile = buildMode == FlutterBuildMode.profile;
        final device = profile
            ? ('ABCD1234', DeviceSearchMode.usb)
            : ('iPhone', DeviceSearchMode.wifi);
        final events = <String>[];
        const result = PackResult(
          outputPath: 'build/Runner.app',
          bundleId: 'dev.example.app',
        );
        final runner = CommandRunner<void>('xcross', 'test')
          ..addCommand(
            DartNativeRunCommand.withSeams(
              application.runtime,
              application.pymd,
              sockets: application.sockets,
              precheck: ({required mode, selector}) async {
                events.add('precheck');
                expect((selector, mode), device);
                return null;
              },
              pack: (options) async {
                events.add('pack');
                expect(options.buildMode, buildMode);
                expect(options.target, 'lib/other.dart');
                expect(options.pub, isFalse);
                return result;
              },
              runDevice:
                  ({
                    required pack,
                    required selector,
                    required mode,
                    required launchProfile,
                  }) async {
                    events.add('launch');
                    expect(pack, same(result));
                    expect((selector, mode), device);
                    expect(launchProfile.buildMode, buildMode);
                    expect(launchProfile.hotReload, isNull);
                    expect(launchProfile.debuggingEnabled, profile);
                    const args = ['--route=/home', 'first', 'second'];
                    final launch = launchProfile.argumentsForLaunch(
                      isDap: false,
                      vmServiceBindAddress: '0.0.0.0',
                    );
                    if (profile) {
                      expect(
                        launch,
                        containsAllInOrder([
                          '--enable-dart-profiling',
                          '--vm-service-host=0.0.0.0',
                          ...args,
                        ]),
                      );
                    } else {
                      expect(launch, args);
                    }
                  },
            ),
          );
        await runner.run([
          'run',
          '--${buildMode.name}',
          '-d',
          'iPhone',
          if (profile) ...[
            '-u',
            'ABCD1234',
            '--usb',
            '--device-connection=wireless',
          ] else ...[
            '--wifi',
            '--device-connection=attached',
          ],
          '--target=lib/other.dart',
          '--no-pub',
          '--route=/home',
          '-a',
          'first',
          '-a',
          'second',
        ]);
        expect(events, ['precheck', 'pack', 'launch']);
      },
    );
  }

  test(
    'inspect project recognizes only direct DartNative dependencies',
    () async {
      final temp = Directory.systemTemp.createTempSync('inspect-dn-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final files = DoctorServiceFileSystem(p.posix, '/project', temp.path);
      Future<String> inspect(String section, {bool json = false}) async {
        files
            .file('/project/pubspec.yaml')
            .writeAsStringSync(
              'name: layout_basics\n$section:\n  dartnative: ^1.0.0\n',
            );
        final output = StringBuffer();
        final cli = CommandRunner<void>('inspect', 'test')
          ..addCommand(
            InspectProjectCommand(
              detectFramework: detectDartNativeFramework,
              fileSystem: files,
              paths: p.posix,
              pbxReader: PbxProjectReader(files, p.posix),
              projectRoot: () => '/project',
              write: output.write,
            ),
          );
        await cli.run(['project', if (json) '--json']);
        return output.toString();
      }

      final report =
          jsonDecode(await inspect('dependencies', json: true))
              as Map<String, Object?>;
      expect(report['framework'], 'dartnative');
      expect(await inspect('dependencies'), contains('Framework: dartnative'));
      expect(
        await inspect('dev_dependencies'),
        isNot(contains('Framework: dartnative')),
      );
    },
  );
}
