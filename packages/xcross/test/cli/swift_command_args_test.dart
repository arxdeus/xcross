// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:args/command_runner.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/logging/ndjson_events.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/shared/diagnostics/device_probe.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_build_platform.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/doctor_sections.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/composition/cli/swift_build_command.dart';
import 'package:xcross/src/composition/cli/swift_command.dart';
import 'package:xcross/src/composition/cli/swift_install_command.dart';
import 'package:xcross/src/composition/cli/swift_run_command.dart';
import 'package:xcross/src/composition/ios_target.dart';
import 'package:xcross/src/shared/cli/basic/doctor_environment_checks.dart';
import 'package:xcross/src/shared/cli/basic/doctor_models.dart';
import 'package:xcross/src/shared/cli/swift/swift_clean_command.dart';
import 'package:xcross/src/shared/cli/swift/swift_new_command.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/target/iphone/device/core_device_launch_profile.dart';
import 'package:xcross/src/target/iphone/device/device_backend.dart';
import 'package:xcross/src/target/iphone/device/device_bundle_signing.dart';
import 'package:xcross/src/target/iphone/device/device_run_operation.dart';
import 'package:xcross/src/target/iphone/swift_app/iphone_swift_app_target.dart';
import 'package:xcross/src/target/simulator/swift_app/simulator_swift_app_target.dart';

import '../log_fixture.dart' as log_fixture;
import 'doctor_environment_checks_test.dart';
import 'runtime_fixture.dart';

@internal
final class SwiftRecordingDeviceBackend implements DeviceBackend {
  SwiftRecordingDeviceBackend(this.events, this.device);

  final List<String> events;
  final Device device;

  @override
  Future<Device> resolveDevice({
    required DeviceSearchMode mode,
    String? selector,
  }) async {
    events.add('resolveDevice:$selector');
    return device;
  }

  @override
  Future<String> install(
    String appOrIpaPath, {
    required Device device,
    required String bundleId,
    String? projectRoot,
  }) async {
    events.add('install:${device.udid}');
    return bundleId;
  }

  @override
  Future<String> sign(
    String appPath, {
    required Device device,
    required String bundleId,
    String? projectRoot,
  }) async => bundleId;

  @override
  Future<String> signForDevices(
    String appPath, {
    required List<String> deviceUdids,
    required String bundleId,
    String? projectRoot,
  }) async => bundleId;
}

Future<String> _unexpectedSign({
  required String appPath,
  required String bundleId,
  required String? projectRoot,
  required String? udid,
  required String? deviceSelector,
}) => throw StateError('unexpected sign of $appPath');

@internal
final class SwiftDoctorDiagnostics implements DeviceDiagnostics {
  @override
  Future<String> resolveExecutable() async => '/selected/pymd';

  @override
  Future<List<Device>> devices() async => [];

  @override
  Future<int?> osMajorVersion(Device device) async => 17;
}

void main() {
  PlatformHostInterface nativeHost(Directory dir) => Platform.isWindows
      ? WindowsHost(currentDirectory: dir.path)
      : LinuxHost(currentDirectory: dir.path);

  DoctorServiceFileSystem logicalProjectFiles() {
    final root = Directory.systemTemp.createTempSync('xcross-swift-test-');
    addTearDown(() => root.deleteSync(recursive: true));
    return DoctorServiceFileSystem(p.posix, '/', root.path);
  }

  group('SwiftCommand registration and build features', () {
    test('is registered by top-level runner with all subcommands', () {
      final runner = XcrossCli.buildRunner(
        testApplication(),
        configTerminal: TestTerminal(),
      );

      expect(runner.commands.keys, contains('swift'));
      expect(runner.description, contains('Flutter'));
      expect(runner.description, contains('Compose Multiplatform'));
      expect(runner.description, contains('Swift'));
      expect(runner.usage, contains('swift'));
      expect(
        runner.commands['swift']!.subcommands.keys,
        containsAll(['build', 'run', 'install', 'new', 'clean', 'doctor']),
      );
      expect(
        runner.commands['swift']!.subcommands['doctor']!.description,
        contains('Swift'),
      );
    });

    test('SwiftCommand exposes build, run, install, new, clean', () {
      final application = testApplication();
      expect(
        SwiftCommand(
          application.runtime,
          application.pymd,
          application.sockets,
        ).subcommands.keys,
        containsAll(['build', 'run', 'install', 'new', 'clean']),
      );
    });

    test(
      'XcrossBuildFeatures wires SwiftAppTarget and SwiftAppPackOperation on device and simulator on non-macOS hosts',
      () {
        for (final host in <PlatformHostInterface>[
          LinuxHost(architecture: 'x64'),
          WindowsHost(architecture: 'x64'),
        ]) {
          final application = testApplication(fileSystem: host.fileSystem);
          final physical = composeBuildFeatures('iphone', application.runtime);
          expect(physical.swiftAppTarget, isA<IPhoneSwiftAppTarget>());
          expect(
            physical.swiftAppOperation.target,
            same(physical.swiftAppTarget),
          );

          final simulator = composeBuildFeatures(
            'simulator',
            application.runtime,
          );
          expect(simulator.swiftAppTarget, isA<SimulatorSwiftAppTarget>());
          expect(
            simulator.swiftAppOperation.target,
            same(simulator.swiftAppTarget),
          );
          expect(
            simulator.composeOperation.context.runner.host,
            same(application.runtime.host),
          );
        }
      },
    );
  });

  group('SwiftNewCommand', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('swift-new-cmd-');
    });

    tearDown(() => root.deleteSync(recursive: true));

    test(
      'scaffolds project with defaults and logs files + next steps',
      () async {
        final log = log_fixture.testLog();
        final host = nativeHost(root);
        final runner = CommandRunner<void>('xcross', 'test')
          ..addCommand(SwiftNewCommand(host: host, log: log));

        await runner.run(['new', 'SampleApp']);

        final projectDir = p.join(root.path, 'SampleApp');
        expect(File(p.join(projectDir, 'Package.swift')).existsSync(), isTrue);
        expect(
          File(p.join(projectDir, 'xcross_project.yaml')).existsSync(),
          isTrue,
        );
        expect(
          File(
            p.join(projectDir, '.sourcekit-lsp', 'config.json'),
          ).existsSync(),
          isTrue,
        );

        final output = (log.output as log_fixture.TestLogOutput).messages.join(
          '\n',
        );
        expect(output, contains('Package.swift'));
        expect(output, contains('xcross_project.yaml'));
        expect(output, contains('xcross swift doctor'));
        expect(output, contains('xcross swift build'));
        expect(output, contains('xcross swift run'));
      },
    );

    test(
      'supports --org-id, --bundle-id, --executable, --skip-lsp, --directory, and --force',
      () async {
        final parentDir = Directory(p.join(root.path, 'workspace'))
          ..createSync();
        final host = nativeHost(root);
        final runner = CommandRunner<void>('xcross', 'test')
          ..addCommand(SwiftNewCommand(host: host, log: log_fixture.testLog()));

        await runner.run([
          'new',
          'ExecDemo',
          '--org-id',
          'dev.acme',
          '--bundle-id',
          'dev.acme.custom',
          '--executable',
          '--skip-lsp',
          '--directory',
          parentDir.path,
        ]);

        final projectDir = p.join(parentDir.path, 'ExecDemo');
        final pkg = File(
          p.join(projectDir, 'Package.swift'),
        ).readAsStringSync();
        expect(pkg, contains('.executable('));
        final projectYaml = File(
          p.join(projectDir, 'xcross_project.yaml'),
        ).readAsStringSync();
        expect(projectYaml, contains('bundle_id: "dev.acme.custom"'));
        expect(projectYaml, contains('skip_lsp: true'));
        expect(
          File(
            p.join(projectDir, '.sourcekit-lsp', 'config.json'),
          ).existsSync(),
          isFalse,
        );

        await expectLater(
          runner.run(['new', 'ExecDemo', '--directory', parentDir.path]),
          throwsA(isA<XcrossError>()),
        );

        await runner.run([
          'new',
          'ExecDemo',
          '--directory',
          parentDir.path,
          '--force',
        ]);
      },
    );

    test(
      'rejects missing/extra positional args and empty --directory',
      () async {
        final host = nativeHost(root);
        final runner = CommandRunner<void>('xcross', 'test')
          ..addCommand(SwiftNewCommand(host: host, log: log_fixture.testLog()));

        await expectLater(runner.run(['new']), throwsA(isA<UsageException>()));
        await expectLater(
          runner.run(['new', 'A', 'B']),
          throwsA(isA<UsageException>()),
        );
        await expectLater(
          runner.run(['new', 'A', '--directory', '   ']),
          throwsA(isA<UsageException>()),
        );
      },
    );
  });

  group('SwiftCleanCommand', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('swift-clean-cmd-');
    });

    tearDown(() => root.deleteSync(recursive: true));

    test(
      'removes build/xcross-ios and build/xcross-ios-simulator only',
      () async {
        final host = nativeHost(root);
        final pathsToClean = [
          p.join(root.path, 'build', 'xcross-ios', 'simulator', 'Demo.app'),
          p.join(root.path, 'build', 'xcross-ios', 'intermediates', 'obj.o'),
          p.join(root.path, 'build', 'xcross-ios-simulator', 'Demo.app'),
        ];
        for (final filePath in pathsToClean) {
          File(filePath).createSync(recursive: true);
        }
        final keep = [
          File(p.join(root.path, 'Sources', 'App.swift'))
            ..createSync(recursive: true),
          File(p.join(root.path, 'build', 'keep.txt'))
            ..createSync(recursive: true),
        ];

        final log = log_fixture.testLog();
        final cmd = SwiftCleanCommand(
          host: host,
          log: log,
          projectRoot: root.path,
        );
        await cmd.run();

        expect(
          Directory(p.join(root.path, 'build', 'xcross-ios')).existsSync(),
          isFalse,
        );
        expect(
          Directory(
            p.join(root.path, 'build', 'xcross-ios-simulator'),
          ).existsSync(),
          isFalse,
        );
        for (final kept in keep) {
          expect(kept.existsSync(), isTrue);
        }

        // Second clean is a no-op.
        await cmd.run();
        final messages = (log.output as log_fixture.TestLogOutput).messages
            .join('\n');
        expect(messages, contains('No xcross Swift build caches found'));
      },
    );
  });

  group('SwiftBuildCommand', () {
    late Command<void> command;

    setUp(() {
      command = SwiftBuildCommand(testRuntime(), testApplication().pymd);
    });

    test('defaults to debug configuration, iphone target, ipa off', () {
      final results = command.argParser.parse([]);
      expect(results.option('configuration'), 'debug');
      expect(results.flag('ipa'), isFalse);
      expect(results.flag('sign'), isFalse);
      expect(results.option('target-platform'), 'iphone');
      expect(results.option('export-method'), 'development');
      expect(results.option('project'), isNull);
      expect(results.option('scheme'), isNull);
      expect(results.option('product'), isNull);
    });

    test(
      'forwards --project, --scheme, --product, --bundle-id, --app-name, --configuration',
      () async {
        final seen = <SwiftBuildOptions>[];
        final cmd = SwiftBuildCommand.withSeams(
          log: log_fixture.testLog(),
          packOperation: ({required options, required targetPlatform}) async {
            seen.add(options);
            return const PackResult(
              outputPath: 'build/xcross-ios/Demo.app',
              bundleId: 'dev.example.demo',
            );
          },
          packageIpa: (_) async => throw StateError('unexpected IPA'),
          sign: _unexpectedSign,
          logDone: (_) {},
        );
        final runner = CommandRunner<void>('xcross', 'test')..addCommand(cmd);

        await runner.run([
          'build',
          '--swift-backend',
          'native-legacy',
          '--configuration',
          'release',
          '--project',
          'App.xcodeproj',
          '--scheme',
          'AppScheme',
          '--product',
          'AppTarget',
          '--bundle-id',
          'dev.example.custom',
          '--app-name',
          'CustomName',
        ]);

        expect(seen.single.configuration, SwiftConfiguration.release);
        expect(seen.single.swiftBackend, 'native-legacy');
        expect(seen.single.projectPath, 'App.xcodeproj');
        expect(seen.single.scheme, 'AppScheme');
        expect(seen.single.product, 'AppTarget');
        expect(seen.single.bundleId, 'dev.example.custom');
        expect(seen.single.appName, 'CustomName');
        expect(seen.single.ipa, isFalse);
      },
    );

    test('passes simulator target and rejects simulator IPA', () async {
      final targets = <String>[];
      final cmd = SwiftBuildCommand.withSeams(
        log: log_fixture.testLog(),
        packOperation: ({required options, required targetPlatform}) async {
          targets.add(targetPlatform);
          return const PackResult(
            outputPath: 'build/xcross-ios/simulator/Demo.app',
            bundleId: 'dev.example.demo',
          );
        },
        packageIpa: (_) async => throw StateError('unexpected IPA'),
        sign: _unexpectedSign,
        logDone: (_) {},
      );
      final runner = CommandRunner<void>('xcross', 'test')..addCommand(cmd);
      await runner.run(['build', '--target-platform', 'simulator']);
      expect(targets, ['simulator']);

      final reject = CommandRunner<void>('xcross', 'test')
        ..addCommand(SwiftBuildCommand(testRuntime(), testApplication().pymd));
      await expectLater(
        reject.run(['build', '--target-platform', 'simulator', '--ipa']),
        throwsA(isA<XcrossError>()),
      );
    });

    test(
      'signs, packages IPA, logs summary, and emits artifact events',
      () async {
        final bytes = <int>[];
        final events = NdjsonEvents(bytes.addAll);
        final log = Log(output: events.logOutput, events: events);
        final writes = <String>[];

        SwiftBuildCommand<LinuxHostInterface> makeCommand({
          bool failSign = false,
        }) => SwiftBuildCommand.withSeams(
          log: log,
          packOperation: ({required options, required targetPlatform}) async =>
              const PackResult(
                outputPath: 'build/xcross-ios/Demo.app',
                bundleId: 'dev.example.demo',
              ),
          packageIpa: (appPath) async {
            writes.add('ipa:$appPath');
            return 'build/xcross-ios/Demo.ipa';
          },
          sign:
              ({
                required appPath,
                required bundleId,
                required projectRoot,
                required udid,
                required deviceSelector,
              }) async {
                if (failSign) throw XcrossError('signing failed');
                writes.add('sign:$appPath:$bundleId:$udid:$deviceSelector');
                return 'TEAM.$bundleId';
              },
          signDistribution:
              ({required appPath, required bundleId, required method}) async {
                writes.add('dist:${method.cliName}:$appPath:$bundleId');
                return bundleId;
              },
          logDone: (msg) {
            writes.add(msg);
            log.logDone(msg);
          },
        );

        List<Map<String, Object?>> decoded() => [
          for (final line in const LineSplitter().convert(utf8.decode(bytes)))
            (jsonDecode(line) as Map).cast<String, Object?>(),
        ];

        await expectLater(
          (CommandRunner<void>(
            'xcross',
            'test',
          )..addCommand(makeCommand(failSign: true))).run(['build', '--sign']),
          throwsA(isA<XcrossError>()),
        );
        expect(decoded().where((e) => e['type'] == 'artifact'), isEmpty);

        bytes.clear();
        writes.clear();
        await (CommandRunner<void>(
          'xcross',
          'test',
        )..addCommand(makeCommand())).run([
          'build',
          '--ipa',
          '--sign',
          '-u',
          '00008030-001A2B3C4D5E6F70',
        ]);
        expect(writes, [
          'sign:build/xcross-ios/Demo.app:dev.example.demo:00008030-001A2B3C4D5E6F70:null',
          'ipa:build/xcross-ios/Demo.app',
          'Wrote build/xcross-ios/Demo.ipa (signed as TEAM.dev.example.demo)',
        ]);
        expect(decoded().where((e) => e['type'] == 'artifact'), [
          {
            'v': 1,
            'type': 'artifact',
            'kind': 'ipa',
            'path': 'build/xcross-ios/Demo.ipa',
          },
        ]);

        bytes.clear();
        writes.clear();
        await (CommandRunner<void>(
          'xcross',
          'test',
        )..addCommand(makeCommand())).run([
          'build',
          '--configuration',
          'release',
          '--export-method',
          'app-store',
        ]);
        expect(writes, [
          'dist:app-store:build/xcross-ios/Demo.app:dev.example.demo',
          'Wrote build/xcross-ios/Demo.app (signed as dev.example.demo)',
        ]);
        expect(decoded().where((e) => e['type'] == 'artifact'), [
          {
            'v': 1,
            'type': 'artifact',
            'kind': 'app',
            'path': 'build/xcross-ios/Demo.app',
          },
        ]);

        bytes.clear();
        writes.clear();
        await (CommandRunner<void>(
          'xcross',
          'test',
        )..addCommand(makeCommand())).run(['build', '--ipa']);
        expect(writes, [
          'ipa:build/xcross-ios/Demo.app',
          startsWith('Wrote unsigned build/xcross-ios/Demo.ipa'),
        ]);
      },
    );

    for (final flags in [
      ['--export-method', 'app-store'],
      ['--export-method', 'ad-hoc', '-u', '00008030-001A2B3C4D5E6F70'],
      ['--export-method', 'ad-hoc', '--target-platform', 'simulator'],
      ['-d', 'phone'],
      ['--sign', '--target-platform', 'simulator'],
    ]) {
      test('rejects invalid signing/export flags $flags', () async {
        final runner = CommandRunner<void>(
          'xcross',
          'test',
        )..addCommand(SwiftBuildCommand(testRuntime(), testApplication().pymd));
        await expectLater(
          runner.run(['build', ...flags]),
          throwsA(isA<UsageException>()),
        );
      });
    }

    test('rejects malformed UDID before packing', () async {
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(SwiftBuildCommand(testRuntime(), testApplication().pymd));
      await expectLater(
        runner.run(['build', '--sign', '-u', 'not-a-udid']),
        throwsA(isA<XcrossError>()),
      );
    });
  });

  const uuid = '11111111-2222-3333-4444-555555555555';
  const simulatorFlags = ['--target-platform', 'simulator', '--udid', uuid];
  const simulatorList =
      '{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-0":[{"state":"Booted","udid":"$uuid"}]}}';

  group('SwiftInstallCommand', () {
    late List<List<String>> simctlCalls;
    late List<({SwiftBuildOptions options, String targetPlatform})> packed;
    late List<
      ({
        String appPath,
        String bundleId,
        String? projectRoot,
        String? selector,
        DeviceSearchMode mode,
      })
    >
    installed;
    late DoctorServiceFileSystem files;

    setUp(() {
      packed = [];
      installed = [];
      simctlCalls = [];
      files = logicalProjectFiles();
      files.directory('/project').createSync(recursive: true);
    });

    Future<void> run(
      List<String> args, {
      PackResult packResult = const PackResult(
        outputPath: 'build/xcross-ios/Demo.app',
        bundleId: 'dev.example.demo',
      ),
    }) {
      final application = testApplication(fileSystem: files);
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          SwiftInstallCommand.withSeams(
            application.runtime,
            application.pymd,
            simctl: (args) async {
              simctlCalls.add(args);
              return simulatorList;
            },
            packOperation: ({required options, required targetPlatform}) async {
              packed.add((options: options, targetPlatform: targetPlatform));
              return packResult;
            },
            installDevice:
                ({
                  required appPath,
                  required bundleId,
                  required projectRoot,
                  required selector,
                  required mode,
                }) async {
                  installed.add((
                    appPath: appPath,
                    bundleId: bundleId,
                    projectRoot: projectRoot,
                    selector: selector,
                    mode: mode,
                  ));
                  return DeviceInstallResult(
                    bundleId: bundleId,
                    deviceName: 'Test iPhone',
                  );
                },
          ),
        );
      return runner.run(['install', ...args]);
    }

    test(
      'installs prebuilt simulator bundle without building or signing',
      () async {
        const app = '/project/Demo.app';
        files.directory(app).createSync(recursive: true);
        files
            .file('$app/Info.plist')
            .writeAsBytesSync(
              Uint8List.sublistView(
                PropertyListSerialization.dataWithPropertyList({
                  'CFBundleIdentifier': 'app.test',
                }),
              ),
            );
        await run([...simulatorFlags, '--app', app]);
        expect(packed, isEmpty);
        expect(installed, isEmpty);
        expect(simctlCalls, [
          ['list', '--json', 'devices'],
          ['install', uuid, app],
        ]);
      },
    );

    test('simulator install builds only for simulator', () async {
      await run(simulatorFlags);
      expect(packed.single.targetPlatform, 'simulator');
      expect(installed, isEmpty);
      expect(simctlCalls.last, ['install', uuid, 'build/xcross-ios/Demo.app']);
    });

    test('rejects ambiguous simulator selectors before deployment', () async {
      for (final flags in [
        ['--target-platform', 'simulator'],
        ['--target-platform', 'simulator', '-u', 'booted'],
        [...simulatorFlags, '--wifi'],
        [...simulatorFlags, '-d', 'Phone'],
        [...simulatorFlags, '--device-connection', 'both'],
      ]) {
        await expectLater(run(flags), throwsA(isA<UsageException>()));
      }
      expect(simctlCalls, isEmpty);
      expect(installed, isEmpty);
      expect(packed, isEmpty);
    });

    test('defaults to release configuration and installs on device', () async {
      await run([]);
      expect(packed.single.options.configuration, SwiftConfiguration.release);
      expect(packed.single.options.swiftBackend, isNull);
      expect(packed.single.targetPlatform, 'iphone');
      expect(installed.single.appPath, 'build/xcross-ios/Demo.app');
      expect(installed.single.bundleId, 'dev.example.demo');
      expect(installed.single.mode, DeviceSearchMode.all);
    });

    test('passes build and device options through', () async {
      await run([
        '--swift-backend',
        'swiftbuild',
        '--configuration',
        'debug',
        '--project',
        'App.xcodeproj',
        '--scheme',
        'App',
        '--product',
        'AppTarget',
        '--bundle-id',
        'dev.example.custom',
        '--app-name',
        'CustomApp',
        '-d',
        'iPhone',
        '-u',
        'UDID1234',
        '--wifi',
      ]);

      expect(packed.single.options.configuration, SwiftConfiguration.debug);
      expect(packed.single.options.swiftBackend, 'swiftbuild');
      expect(packed.single.options.projectPath, 'App.xcodeproj');
      expect(packed.single.options.scheme, 'App');
      expect(packed.single.options.product, 'AppTarget');
      expect(packed.single.options.bundleId, 'dev.example.custom');
      expect(packed.single.options.appName, 'CustomApp');
      expect(installed.single.selector, 'UDID1234');
      expect(installed.single.mode, DeviceSearchMode.wifi);
    });

    for (final flags in [
      ['--app', 'build/Demo.app', '--configuration', 'debug'],
      ['--app', 'build/Demo.app', '--swift-backend', 'swiftbuild'],
      ['--app', 'build/Demo.app', '--project', 'Package.swift'],
      ['--app', 'build/Demo.app', '--scheme', 'App'],
      ['--app', 'build/Demo.app', '--product', 'App'],
      ['--app', 'build/Demo.app', '--bundle-id', 'dev.example.app'],
      ['--app', 'build/Demo.app', '--app-name', 'Demo'],
    ]) {
      test('rejects --app combined with build-only flags $flags', () async {
        await expectLater(
          run(flags),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              contains('cannot be used with --app'),
            ),
          ),
        );
      });
    }

    test(
      '--app installs prebuilt bundle with binary or XML Info.plist',
      () async {
        const appDir = '/project/Prebuilt.app';
        files.directory(appDir).createSync(recursive: true);
        final data = PropertyListSerialization.dataWithPropertyList({
          'CFBundleIdentifier': 'dev.example.binaryplist',
        });
        files
            .file('$appDir/Info.plist')
            .writeAsBytesSync(Uint8List.sublistView(data));

        await run(['--app', appDir]);

        expect(packed, isEmpty);
        expect(installed.single.appPath, appDir);
        expect(installed.single.bundleId, 'dev.example.binaryplist');
      },
    );

    test('--app rejects missing bundle or missing Info.plist', () async {
      await expectLater(
        run(['--app', '/project/Missing.app']),
        throwsA(isA<XcrossError>()),
      );
      const noPlist = '/project/NoPlist.app';
      files.directory(noPlist).createSync(recursive: true);
      await expectLater(run(['--app', noPlist]), throwsA(isA<XcrossError>()));
    });
  });

  group('SwiftRunCommand', () {
    const pack = PackResult(
      outputPath: 'build/xcross-ios/Demo.app',
      bundleId: 'app.test',
    );
    const phone = Device(name: 'Phone', udid: 'U1', type: ConnectionType.usb);

    DeviceRunOperation recordingOperation(List<String> events) =>
        DeviceRunOperation(
          log: log_fixture.testLog(),
          backend: SwiftRecordingDeviceBackend(events, phone),
          osVersion: (device) async {
            events.add('osMajor:${device.udid}');
            return '18.0';
          },
          terminate: ({required udid, required bundleId}) async {
            events.add('terminate:$udid');
          },
          launch:
              ({
                required udid,
                required bundleId,
                required profile,
                onRestartRequested,
              }) async {
                events.add('launch:$udid');
              },
        );

    test('parses device, build, watch (-w), and app arguments', () {
      final application = testApplication();
      final cmd = SwiftRunCommand(
        application.runtime,
        application.pymd,
        sockets: application.sockets,
      );
      final results = cmd.argParser.parse([
        '-d',
        'iPhone',
        '-u',
        'UDID',
        '--usb',
        '--wifi',
        '--device-connection',
        'wireless',
        '--configuration',
        'release',
        '--project',
        'App.xcodeproj',
        '--scheme',
        'App',
        '--product',
        'App',
        '--bundle-id',
        'dev.example.app',
        '--app-name',
        'App',
        '-a',
        'arg1',
        '--app-argument',
        'arg2',
        '-w',
        '-v',
      ]);
      expect(results.option('device-id'), 'iPhone');
      expect(results.option('udid'), 'UDID');
      expect(results.flag('usb'), isTrue);
      expect(results.flag('wifi'), isTrue);
      expect(results.option('device-connection'), 'wireless');
      expect(results.option('configuration'), 'release');
      expect(results.option('project'), 'App.xcodeproj');
      expect(results.option('scheme'), 'App');
      expect(results.option('product'), 'App');
      expect(results.option('bundle-id'), 'dev.example.app');
      expect(results.option('app-name'), 'App');
      expect(results.multiOption('app-argument'), ['arg1', 'arg2']);
      expect(results.flag('watch'), isTrue);
      expect(results.flag('verbose'), isTrue);
    });

    test(
      'simulator run checks target, builds, installs and launches with arguments',
      () async {
        final events = <List<String>>[];
        final runtime = testRuntime();
        final runner = CommandRunner<void>('xcross', 'test')
          ..addCommand(
            SwiftRunCommand.withSeams(
              log: log_fixture.testLog(),
              files: runtime.host.fileSystem,
              paths: runtime.host.paths.context,
              projectRoot: '/project',
              precheck: ({required mode, selector}) => fail('device precheck'),
              runDevice:
                  ({
                    required pack,
                    required selector,
                    required mode,
                    required launchProfile,
                    onRestartRequested,
                  }) => fail('device launch'),
              simctl: (args) async {
                events.add(args);
                return simulatorList;
              },
              packOperation:
                  ({required options, required targetPlatform}) async {
                    events.add(['build', targetPlatform]);
                    return pack;
                  },
            ),
          );
        await expectLater(
          runner.run(['run', ...simulatorFlags, '--watch']),
          throwsA(isA<UsageException>()),
        );
        await expectLater(
          runner.run([
            'run',
            '--target-platform',
            'simulator',
            '-u',
            uuid.replaceFirst('1', '2'),
          ]),
          throwsA(isA<XcrossError>()),
        );
        expect(events, [
          ['list', '--json', 'devices'],
        ]);
        events.clear();
        await runner.run([
          'run',
          ...simulatorFlags,
          '--app-argument=--demo',
          '-a',
          'two words',
        ]);
        expect(events, [
          ['list', '--json', 'devices'],
          ['build', 'simulator'],
          ['install', uuid, pack.appPath],
          [
            'launch',
            '--terminate-running-process',
            uuid,
            pack.bundleId,
            '--demo',
            'two words',
          ],
        ]);
      },
    );

    test('stops before packing when precheck fails', () async {
      final events = <String>[];
      final runtime = testRuntime();
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          SwiftRunCommand.withSeams(
            log: log_fixture.testLog(),
            files: runtime.host.fileSystem,
            paths: runtime.host.paths.context,
            projectRoot: '/test/project',
            precheck: ({required mode, selector}) {
              events.add('precheck:$selector');
              return Future.error(
                XcrossError('[device.ios_unsupported] Phone runs iOS 16.'),
              );
            },
            packOperation: ({required options, required targetPlatform}) async {
              events.add('build');
              return pack;
            },
            runDevice:
                ({
                  required pack,
                  required selector,
                  required mode,
                  required launchProfile,
                  onRestartRequested,
                }) async {
                  events.add('run');
                },
          ),
        );

      await expectLater(
        runner.run(['run', '-d', 'U1']),
        throwsA(isA<XcrossError>()),
      );
      expect(events, ['precheck:U1']);
    });

    test(
      'executes precheck -> build -> run reusing PrecheckedDevice and clears for watch restarts',
      () async {
        final events = <String>[];
        final session = SwiftDeviceSession();
        final runtime = testRuntime();
        final runner = CommandRunner<void>('xcross', 'test')
          ..addCommand(
            SwiftRunCommand.withDeviceOperation(
              log: log_fixture.testLog(),
              files: runtime.host.fileSystem,
              paths: runtime.host.paths.context,
              projectRoot: '/test/project',
              session: session,
              resolveOperation: () async => recordingOperation(events),
              packOperation:
                  ({required options, required targetPlatform}) async {
                    events.add('build');
                    return pack;
                  },
            ),
          );

        await runner.run(['run', '-d', 'U1']);
        expect(events, [
          'resolveDevice:U1',
          'osMajor:U1',
          'build',
          'install:U1',
          'terminate:U1',
          'launch:U1',
        ]);
        expect(session.prechecked, isNull);
      },
    );

    test(
      '-w watch session rebuilds and relaunches on source changes',
      () async {
        final temp = Directory.systemTemp.createTempSync('swift-run-watch-');
        addTearDown(() => temp.deleteSync(recursive: true));
        final srcFile = File(p.join(temp.path, 'Sources', 'App.swift'))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('v1');

        final host = nativeHost(temp);
        final launched = <String>[];
        final seenProfiles = <CoreDeviceLaunchProfile>[];
        var builds = 0;

        final cmd = SwiftRunCommand.withSeams(
          log: log_fixture.testLog(),
          files: host.fileSystem,
          paths: host.paths.context,
          projectRoot: temp.path,
          packOperation: ({required options, required targetPlatform}) async {
            expect(options.swiftBackend, 'native-legacy');
            builds++;
            return PackResult(
              outputPath: p.join(temp.path, 'App_$builds.app'),
              bundleId: 'dev.example.watch',
              projectRoot: temp.path,
            );
          },
          runDevice:
              ({
                required pack,
                required selector,
                required mode,
                required launchProfile,
                onRestartRequested,
              }) async {
                launched.add(pack.outputPath);
                seenProfiles.add(launchProfile);
                if (launched.length == 1) {
                  srcFile.writeAsStringSync('v2');
                  expect(await onRestartRequested!(), isTrue);
                }
              },
        );
        final runner = CommandRunner<void>('xcross', 'test')..addCommand(cmd);

        await runner.run([
          'run',
          '--swift-backend',
          'native-legacy',
          '--watch',
          '-a',
          '--flag',
        ]);

        expect(builds, 2);
        expect(launched, [
          p.join(temp.path, 'App_1.app'),
          p.join(temp.path, 'App_2.app'),
        ]);
        expect(seenProfiles.first.buildMode, isNull);
        expect(seenProfiles.first.arguments, ['--flag']);
      },
    );

    test(
      '-w watch session watches external --project container directory outside projectRoot',
      () async {
        final temp = Directory.systemTemp.createTempSync(
          'swift-run-watch-ext-',
        );
        addTearDown(() => temp.deleteSync(recursive: true));
        final workspaceRoot = Directory(p.join(temp.path, 'app-root'))
          ..createSync(recursive: true);
        final externalPkg = Directory(p.join(temp.path, 'external-pkg'))
          ..createSync(recursive: true);
        final extSource =
            File(p.join(externalPkg.path, 'Sources', 'ExtApp', 'App.swift'))
              ..parent.createSync(recursive: true)
              ..writeAsStringSync('import SwiftUI\n// v1\n');
        File(p.join(externalPkg.path, 'Package.swift')).writeAsStringSync('''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "ExtApp",
    targets: [.executableTarget(name: "ExtApp")]
)
''');

        final host = nativeHost(workspaceRoot);
        final launched = <String>[];
        var builds = 0;

        final cmd = SwiftRunCommand.withSeams(
          log: log_fixture.testLog(),
          files: host.fileSystem,
          paths: host.paths.context,
          projectRoot: workspaceRoot.path,
          packOperation: ({required options, required targetPlatform}) async {
            builds++;
            return PackResult(
              outputPath: p.join(workspaceRoot.path, 'Ext_$builds.app'),
              bundleId: 'dev.example.ext',
              projectRoot: workspaceRoot.path,
            );
          },
          runDevice:
              ({
                required pack,
                required selector,
                required mode,
                required launchProfile,
                onRestartRequested,
              }) async {
                launched.add(pack.outputPath);
                if (launched.length == 1) {
                  extSource.writeAsStringSync('import SwiftUI\n// v2\n');
                  expect(await onRestartRequested!(), isTrue);
                }
              },
        );
        final runner = CommandRunner<void>('xcross', 'test')..addCommand(cmd);

        await runner.run([
          'run',
          '--watch',
          '--project',
          '../external-pkg/Package.swift',
        ]);

        expect(builds, 2);
        expect(launched, [
          p.join(workspaceRoot.path, 'Ext_1.app'),
          p.join(workspaceRoot.path, 'Ext_2.app'),
        ]);
      },
    );
  });

  group('DoctorSections.swift', () {
    late DoctorServiceFileSystem files;

    void write(String path, String content) => files.file(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(content);

    void installSdk({bool withUiKit = true}) {
      for (final m in ['info.json', 'swift-sdk.json', 'toolset.json']) {
        write('/bundle/$m', '{}');
      }
      write(
        '/bundle/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/'
            'iphoneos/layouts-arm64.yaml',
        'x',
      );
      write(
        '/bundle/Developer/Runtimes/XcodeDefault.xctoolchain/usr/bin/'
            'layouts-arm64.yaml',
        'x',
      );
      const sdk =
          '/bundle/Developer/Platforms/iPhoneOS.platform/Developer/SDKs'
          '/iPhoneOS26.0.sdk/System/Library/Frameworks';
      if (withUiKit) {
        files
            .directory('$sdk/UIKit.framework/Modules')
            .createSync(recursive: true);
        files
            .directory('$sdk/SwiftUI.framework/Modules')
            .createSync(recursive: true);
      }
    }

    DoctorSections<LinuxHostInterface> sectionsFor(
      DoctorServiceFileSystem files,
    ) {
      final runtime = testRuntime(
        fileSystem: files,
        environment: const {'HOME': '/project', 'XCROSS_CACHE_DIR': '/cache'},
      );
      final repository = DarwinSdkRepository(
        runtime.host,
        log: runtime.log,
        installBundle: '/bundle',
      );
      return DoctorSections(
        runtime,
        projectRoot: '/project',
        environment: DoctorEnvironmentChecks(
          hostPlatform: runtime.host,
          hostPolicy: runtime.operations.doctor,
          buildPlatform: const IPhoneBuildPlatform(),
          appleHostServices: runtime.appleHostServices,
          runner: runtime.runner,
          repository: repository,
          toolchain: runtime.darwinToolchain,
          deviceDiagnostics: SwiftDoctorDiagnostics(),
          sdkMismatch: (_) async => null,
          sdkToolchainIdentity: () async => {},
          createAppleHttpClient: () => throw StateError('Unexpected HTTP'),
        ),
      );
    }

    setUp(() => files = logicalProjectFiles());

    test('exposes the optional CocoaPods tools in Swift doctor', () {
      final sections = sectionsFor(files);
      expect(sections.swift.map((s) => s.title), [
        'Swift project',
        'Swift toolchain',
        'Optional CocoaPods tools',
        'Deployment',
      ]);
    });

    test('warns outside a Swift/Xcode project', () async {
      final checks = await sectionsFor(files).swiftProject();
      expect(checks.single.status, DoctorStatus.warning);
      expect(checks.single.message, contains('Package.swift'));
    });

    test(
      'inspects SwiftPM project, xcross_project.yaml, and Swift imports',
      () async {
        write('/project/Package.swift', '''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "PkgApp",
    platforms: [.iOS(.v17)],
    products: [.library(name: "PkgApp", targets: ["PkgApp"])],
    targets: [.target(name: "PkgApp")]
)
''');
        write(
          '/project/xcross_project.yaml',
          'swift:\n  org_id: com.example\n',
        );
        write('/project/Sources/PkgApp/App.swift', 'import SwiftUI\n');
        installSdk();

        final checks = await sectionsFor(files).swiftProject();
        expect(
          checks.singleWhere((c) => c.name == 'Project').message,
          contains('SwiftPM package'),
        );
        expect(
          checks.singleWhere((c) => c.name == 'Product').message,
          'PkgApp',
        );
        expect(
          checks.singleWhere((c) => c.name == 'Deployment target').message,
          'iOS 17.0',
        );
        expect(
          checks.singleWhere((c) => c.name == 'xcross_project.yaml').status,
          DoctorStatus.success,
        );
        expect(
          checks.singleWhere((c) => c.name == 'Swift imports').status,
          DoctorStatus.success,
        );

        write(
          '/project/Sources/PkgApp/App.swift',
          'import SwiftUI\nimport MissingKit\n',
        );
        final failing = await sectionsFor(files).swiftProject();
        final importCheck = failing.singleWhere(
          (c) => c.name == 'Swift imports',
        );
        expect(importCheck.status, DoctorStatus.failure);
        expect(importCheck.message, contains('MissingKit'));
      },
    );

    test(
      'warns on .metal, .xcdatamodeld, and script phases in Xcode projects',
      () async {
        write('/project/App.xcodeproj/project.pbxproj', r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 56;
  objects = {
    P0 = {
      isa = PBXProject;
      buildConfigurationList = PL;
      targets = (T1);
    };
    PL = { isa = XCConfigurationList; buildConfigurations = (C1); };
    C1 = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = { IPHONEOS_DEPLOYMENT_TARGET = 17.0; };
    };
    T1 = {
      isa = PBXNativeTarget;
      name = App;
      buildConfigurationList = TL;
      buildPhases = (S1, R1, SH1);
      productType = "com.apple.product-type.application";
    };
    TL = { isa = XCConfigurationList; buildConfigurations = (TC1); };
    TC1 = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = { PRODUCT_NAME = App; PRODUCT_BUNDLE_IDENTIFIER = com.example.app; };
    };
    S1 = { isa = PBXSourcesBuildPhase; files = (BF1, BF2); };
    R1 = { isa = PBXResourcesBuildPhase; files = (BF3); };
    SH1 = {
      isa = PBXShellScriptBuildPhase;
      name = "Run SwiftLint";
      shellScript = "echo lint";
    };
    BF1 = { isa = PBXBuildFile; fileRef = FR1; };
    BF2 = { isa = PBXBuildFile; fileRef = FR2; };
    BF3 = { isa = PBXBuildFile; fileRef = FR3; };
    FR1 = { isa = PBXFileReference; path = "App/Main.swift"; sourceTree = SOURCE_ROOT; };
    FR2 = { isa = PBXFileReference; path = "App/Shaders.metal"; sourceTree = SOURCE_ROOT; };
    FR3 = { isa = PBXFileReference; path = "App/Model.xcdatamodeld"; sourceTree = SOURCE_ROOT; };
  };
  rootObject = P0;
}
''');
        write('/project/App/Main.swift', 'import UIKit\n');
        write('/project/App/Shaders.metal', 'kernel void f() {}\n');
        files
            .directory('/project/App/Model.xcdatamodeld')
            .createSync(recursive: true);
        installSdk();

        final checks = await sectionsFor(files).swiftProject();
        expect(
          checks.singleWhere((c) => c.name == 'Project').message,
          contains('Xcode project'),
        );
        expect(
          checks.singleWhere((c) => c.name == 'Metal shaders').status,
          DoctorStatus.warning,
        );
        expect(
          checks.singleWhere((c) => c.name == 'Core Data models').status,
          DoctorStatus.warning,
        );
        expect(
          checks.singleWhere((c) => c.name == 'Run script phases').status,
          DoctorStatus.warning,
        );
        expect(
          checks.singleWhere((c) => c.name == 'Swift imports').status,
          DoctorStatus.success,
        );
      },
    );

    test(
      'scans nested SwiftPM package sources from containerPath when xcross_project.yaml sets swift.project',
      () async {
        write('/project/xcross_project.yaml', '''
swift:
  org_id: com.example
  project: SubPkg/Package.swift
''');
        write('/project/SubPkg/Package.swift', '''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "NestedApp",
    platforms: [.iOS(.v17)],
    products: [.library(name: "NestedApp", targets: ["NestedApp"])],
    targets: [
        .target(name: "NestedApp", dependencies: ["LocalHelper"]),
        .target(name: "LocalHelper"),
    ]
)
''');
        write(
          '/project/SubPkg/Sources/NestedApp/App.swift',
          'import SwiftUI\nimport MissingNestedKit\n',
        );
        installSdk();

        final failing = await sectionsFor(files).swiftProject();
        final importCheck = failing.singleWhere(
          (c) => c.name == 'Swift imports',
        );
        expect(importCheck.status, DoctorStatus.failure);
        expect(importCheck.message, contains('MissingNestedKit'));
        expect(
          importCheck.message,
          contains('SubPkg/Sources/NestedApp/App.swift'),
        );

        write(
          '/project/SubPkg/Sources/NestedApp/App.swift',
          'import SwiftUI\nimport LocalHelper\n',
        );
        final passing = await sectionsFor(files).swiftProject();
        expect(
          passing.singleWhere((c) => c.name == 'Swift imports').status,
          DoctorStatus.success,
        );
      },
    );
  });
}
