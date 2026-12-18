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
import 'package:xcross/src/shared/cli/basic/doctor_command.dart';
import 'package:xcross/src/shared/cli/basic/inspect_project_command.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/models/pack_result.dart';

import '../cli/doctor_environment_checks_test.dart';
import '../cli/runtime_fixture.dart';
import '../host_operations_fixtures.dart';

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
              allOf(
                contains('--target'),
                isNot(contains('lib/alternate.dart')),
              ),
            ),
          ),
        );
      },
    );
  }

  test('dn registers doctor and the shared build, install and run parsers', () {
    final runner = XcrossCli.buildRunner(
      testApplication(),
      configTerminal: TestTerminal(),
    );
    expect(runner.commands, isNot(contains('dartnative')));
    final parent = runner.commands['dn']!;
    expect(
      parent.subcommands.keys,
      unorderedEquals(['build', 'doctor', 'install', 'run']),
    );
    final doctor = parent.subcommands['doctor']! as DoctorCommand;
    expect(doctor.framework, 'DartNative');
    expect(doctor.sections.map((s) => s.title), [
      'DartNative project',
      'DartNative SDK',
      'iOS toolchain',
      'CocoaPods',
      'Deployment',
    ]);
    final install = parent.subcommands['install']!;
    expect(install, isA<DartNativeInstallCommand>());
    expect(
      install.argParser.options.keys,
      runner
          .commands['flutter']!
          .subcommands['install']!
          .argParser
          .options
          .keys,
    );
    final installDefaults = install.argParser.parse([]);
    expect(installDefaults.option('device-connection'), 'both');
    expect(installDefaults.option('target'), 'lib/main.dart');
    expect(installDefaults.flag('pub'), isTrue);
    expect(
      () => install.argParser.parse(['--device-connection=invalid']),
      throwsFormatException,
    );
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
        '--',
        '--dart-define=PRIVATE=sensitive',
      ]),
      throwsA(
        isA<UsageException>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('Unexpected arguments'),
            isNot(contains('sensitive')),
            contains('--target'),
          ),
        ),
      ),
    );
  });

  for (final artifacts in ['plugins', 'base', 'missing']) {
    test(
      'dn run uses the installed debug kernel and $artifacts SDK artifacts',
      () async {
        final temp = await Directory.systemTemp.createTemp('dn-session-');
        addTearDown(() => temp.delete(recursive: true));
        final fs = FixtureMappedFileSystem(temp);
        final app = testApplication(
          fileSystem: fs,
          environment: const {'FLUTTER_ROOT': '/stock'},
        );
        const root = '/my app';
        const sdk = '/dn';
        const sdkBin = '$sdk/bin/cache/dart-sdk/bin';
        const snapshot = '$sdkBin/snapshots/frontend_server_aot.dart.snapshot';
        const platform =
            '$root/.dart_tool/dn_platform/flutter_patched_sdk/platform_strong.dill';
        const output = '$root/build/Runner.app';
        const assets = '$output/Frameworks/App.framework/flutter_assets';
        const hooks = '$assets/NativeAssetsManifest.json';
        const packageConfig = '$root/.dart_tool/package_config.json';
        const result = PackResult(
          outputPath: output,
          bundleId: 'dev.example.app',
          projectRoot: root,
          sdkRoot: sdk,
          dartDefines: ['ACTIVE=1', 'FLUTTER_BUILD_NAME=2.3.4'],
        );
        for (final path in [
          if (artifacts != 'missing') snapshot,
          if (artifacts == 'plugins') ...[platform, hooks],
          '$assets/kernel_blob.bin',
          packageConfig,
        ]) {
          fs.file(path)
            ..createSync(recursive: true)
            ..writeAsStringSync('{"configVersion":2,"packages":[]}');
        }
        var launched = false;
        final runner = CommandRunner<void>('xcross', 'test')
          ..addCommand(
            DartNativeRunCommand.withSeams(
              app.runtime,
              app.pymd,
              sockets: app.sockets,
              pack: (options) async => result,
              runDevice:
                  ({
                    required pack,
                    required selector,
                    required mode,
                    required launchProfile,
                  }) async {
                    launched = true;
                    expect(launchProfile.buildMode, FlutterBuildMode.debug);
                    expect(launchProfile.debuggingEnabled, isTrue);
                    final config = launchProfile.hotReload;
                    if (artifacts == 'missing') {
                      expect(config, isNull);
                      return;
                    }
                    expect(config!.dart, '$sdkBin/dartaotruntime');
                    expect(config.frontendServer, snapshot);
                    expect(
                      config.sdkRoot,
                      '$sdk/bin/cache/artifacts/engine/common/flutter_patched_sdk',
                    );
                    expect(config.entrypoint, '$root/lib/other.dart');
                    expect(config.dartDefines, result.dartDefines);
                    expect(config.warmDill, '$assets/kernel_blob.bin');
                    expect(
                      config.outputDill,
                      '$root/build/xcross-dartnative-debug/.hotreload/app.dill',
                    );
                    expect(config.frontendOptions, [
                      '--link-platform',
                      '--experimental-emit-debug-metadata',
                      '--enable-experiment=alternative-invalidation-strategy',
                      if (artifacts == 'plugins') ...[
                        '--platform',
                        p.posix.toUri(platform).toString(),
                        '--native-assets',
                        p.posix.toUri(hooks).toString(),
                      ],
                    ]);
                  },
            ),
          );
        await runner.run(['run', '--target=lib/other.dart']);
        expect(launched, isTrue);
      },
    );
  }

  for (final buildMode in [
    FlutterBuildMode.profile,
    FlutterBuildMode.release,
  ]) {
    test(
      'dn run --${buildMode.name} prechecks and launches AOT without hot reload',
      () async {
        final application = testApplication();
        final profile = buildMode == FlutterBuildMode.profile;
        final expectedSelector = profile ? 'ABCD1234' : 'iPhone';
        final expectedMode = profile
            ? DeviceSearchMode.usb
            : DeviceSearchMode.wifi;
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
                expect(selector, expectedSelector);
                expect(mode, expectedMode);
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
                    expect(selector, expectedSelector);
                    expect(mode, expectedMode);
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
