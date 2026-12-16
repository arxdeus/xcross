// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

// Contract tests for the flutter run/build CLI argument parsers: flag names,
// abbreviations, defaults, and allowed-values that would silently break if
// someone typo'd a flag or changed a default. Only exercises the public
// `Command.argParser` seam from package:args — no private state.
import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/flutter_build_command.dart';
import 'package:xcross/src/composition/cli/flutter_install_command.dart';
import 'package:xcross/src/composition/cli/flutter_run_command.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/shared/cli/basic/auth_command.dart';
import 'package:xcross/src/shared/errors/build_error.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/target/iphone/device/core_device_launch_profile.dart';

import '../log_fixture.dart';
import 'runtime_fixture.dart';

void main() {
  group('flutterBuildModeOf', () {
    Never usage(String message) => throw UsageException(message, '');
    FlutterBuildMode modeOf({
      bool debug = false,
      bool profile = false,
      bool release = false,
    }) => flutterBuildModeOf(
      debug: debug,
      profile: profile,
      release: release,
      usageException: usage,
    );

    test('defaults to debug when no mode flag is given', () {
      expect(modeOf(), FlutterBuildMode.debug);
    });

    test('selects the single given mode', () {
      expect(modeOf(debug: true), FlutterBuildMode.debug);
      expect(modeOf(profile: true), FlutterBuildMode.profile);
      expect(modeOf(release: true), FlutterBuildMode.release);
    });

    test('rejects several mode flags', () {
      for (final flags in [
        (debug: true, profile: true, release: false),
        (debug: true, profile: false, release: true),
        (debug: false, profile: true, release: true),
        (debug: true, profile: true, release: true),
      ]) {
        expect(
          () => modeOf(
            debug: flags.debug,
            profile: flags.profile,
            release: flags.release,
          ),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              'Choose only one of --debug, --profile or --release.',
            ),
          ),
        );
      }
    });
  });

  group('FlutterRunCommand.shouldUseCoreDevice', () {
    test('uses CoreDevice for confirmed iOS 17+ and unknown devices', () {
      expect(FlutterRunCommand.shouldUseCoreDevice(17), isTrue);
      expect(FlutterRunCommand.shouldUseCoreDevice(null), isTrue);
    });

    test('rejects confirmed older devices', () {
      expect(FlutterRunCommand.shouldUseCoreDevice(16), isFalse);
    });
  });

  group('FlutterRunCommand', () {
    late Command<void> command;

    setUp(() {
      final application = testApplication();
      command = FlutterRunCommand(
        application.runtime,
        application.pymd,
        sockets: application.sockets,
      );
    });

    test(
      'defaults: usb/wifi off, device-connection both, target/pub inherited',
      () {
        final results = command.argParser.parse([]);
        expect(results.flag('usb'), isFalse);
        expect(results.flag('wifi'), isFalse);
        expect(results.option('device-connection'), 'both');
        expect(results.option('target'), 'lib/main.dart');
        expect(results.flag('pub'), isTrue);
      },
    );

    test('--usb sets the usb flag', () {
      final results = command.argParser.parse(['--usb']);
      expect(results.flag('usb'), isTrue);
    });

    test('--wifi sets the wifi flag', () {
      final results = command.argParser.parse(['--wifi']);
      expect(results.flag('wifi'), isTrue);
    });

    test('-d sets device-id', () {
      final results = command.argParser.parse(['-d', 'iPhone']);
      expect(results.option('device-id'), 'iPhone');
    });

    test('-u sets udid', () {
      final results = command.argParser.parse(['-u', 'ABCD1234']);
      expect(results.option('udid'), 'ABCD1234');
    });

    test('--device-connection accepts an allowed value', () {
      final results = command.argParser.parse([
        '--device-connection',
        'attached',
      ]);
      expect(results.option('device-connection'), 'attached');
    });

    // Regression check: --device-connection is declared with a fixed
    // `allowed` set (attached/wireless/both); a typo'd or removed value must
    // be rejected at parse time rather than silently reaching
    // DeviceConnection.values.byName and picking an unintended search mode.
    test('--device-connection rejects a value outside the allowed set', () {
      expect(
        () => command.argParser.parse(['--device-connection', 'bogus']),
        throwsFormatException,
      );
    });

    test('--route sets the initial route', () {
      final results = command.argParser.parse(['--route', '/home']);
      expect(results.option('route'), '/home');
    });

    test('-a is repeatable for dart-entrypoint-args', () {
      final results = command.argParser.parse(['-a', 'foo', '-a', 'bar']);
      expect(results.multiOption('dart-entrypoint-args'), ['foo', 'bar']);
    });

    test('-v sets verbose', () {
      final results = command.argParser.parse(['-v']);
      expect(results.flag('verbose'), isTrue);
    });
  });

  group('FlutterRunCommand precompiled launch', () {
    late List<FlutterBuildOptions> packed;
    late List<CoreDeviceLaunchProfile> launched;

    Future<void> run(
      List<String> args, {
      Map<String, String> environment = const {},
    }) {
      final application = testApplication(environment: environment);
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          FlutterRunCommand.withSeams(
            application.runtime,
            application.pymd,
            sockets: application.sockets,
            pack: (options) async {
              packed.add(options);
              return const PackResult(
                outputPath: 'build/Runner.app',
                bundleId: 'dev.example.app',
              );
            },
            runDevice:
                ({
                  required pack,
                  required selector,
                  required mode,
                  required launchProfile,
                }) async => launched.add(launchProfile),
          ),
        );
      return runner.run(['run', ...args]);
    }

    setUp(() {
      packed = [];
      launched = [];
    });

    test('profile builds AOT and launches with the VM Service', () async {
      await run(['--profile', '--route=/home']);

      expect(packed.single.buildMode, FlutterBuildMode.profile);
      final profile = launched.single;
      expect(profile.buildMode, FlutterBuildMode.profile);
      expect(profile.hotReload, isNull);
      expect(profile.debuggingEnabled, isTrue);
      expect(
        profile.argumentsForLaunch(
          isDap: false,
          vmServiceBindAddress: '0.0.0.0',
        ),
        containsAll([
          '--vm-service-host=0.0.0.0',
          '--enable-dart-profiling',
          '--route=/home',
        ]),
      );
    });

    test('release builds AOT and launches without debugging', () async {
      await run(['--release']);

      expect(packed.single.buildMode, FlutterBuildMode.release);
      final profile = launched.single;
      expect(profile.buildMode, FlutterBuildMode.release);
      expect(profile.hotReload, isNull);
      expect(profile.debuggingEnabled, isFalse);
      expect(
        profile.argumentsForLaunch(isDap: false, vmServiceBindAddress: '::0'),
        isEmpty,
      );
    });

    for (final mode in [
      ('--profile', FlutterBuildMode.profile, true),
      ('--release', FlutterBuildMode.release, false),
    ]) {
      test('DAP accepts a ${mode.$1} launch', () async {
        await run([mode.$1], environment: const {'XCROSS_DAP': '1'});

        final profile = launched.single;
        expect(profile.buildMode, mode.$2);
        expect(profile.hotReload, isNull);
        expect(profile.debuggingEnabled, mode.$3);
      });
    }
  });

  test('dartnative exposes only build with the Flutter build parser', () {
    final runner = XcrossCli.buildRunner(
      testApplication(),
      configTerminal: TestTerminal(),
    );
    final parent = runner.commands['dartnative']!;
    expect(parent.subcommands.keys, ['build']);
    final build =
        parent.subcommands['build']! as FlutterBuildCommand<LinuxHostInterface>;
    expect(build.dartNative, isTrue);
    expect(_buildCommand().dartNative, isFalse);
    expect(
      build.argParser.options.keys,
      _buildCommand().argParser.options.keys,
    );
    final args = runner.argParser
        .parse(['dartnative', 'build', '--release', '--ipa', '--sign'])
        .command!
        .command!;
    expect(args.flag('ipa'), isTrue);
    expect(args.flag('sign'), isTrue);
  });

  group('FlutterBuildCommand', () {
    test('accepts explicit simulator debug and preserves device default', () {
      final command = _buildCommand();
      expect(command.argParser.parse([]).option('target-platform'), 'iphone');
      final results = command.argParser.parse([
        '--target-platform',
        'simulator',
        '--debug',
      ]);
      expect(results.option('target-platform'), 'simulator');
      expect(results.flag('debug'), isTrue);
    });

    for (final flags in [
      ['--target-platform', 'simulator', '--ipa'],
      ['--target-platform', 'simulator', '--profile'],
      ['--target-platform', 'simulator', '--release'],
      ['--debug', '--profile'],
    ]) {
      test(
        'rejects unsupported combination $flags before accessing a project',
        () async {
          final runner = CommandRunner<void>('test', 'test')
            ..addCommand(_buildCommand());
          await expectLater(
            runner.run(['build', ...flags]),
            throwsA(switch (flags) {
              _ when flags.contains('--ipa') => isA<XcrossError>(),
              _ when flags.contains('simulator') =>
                isA<XcrossBuildError>().having(
                  (e) => e.message,
                  'message',
                  startsWith(
                    '${flags.last == '--release' ? 'Release' : 'Profile'} '
                    'mode is not supported for simulators.',
                  ),
                ),
              _ => isA<UsageException>(),
            }),
          );
        },
      );
    }

    late Command<void> command;

    setUp(() => command = _buildCommand());

    for (final flags in [
      ['-d', 'phone'],
      ['--udid', '0000'],
      ['--sign', '--target-platform', 'simulator'],
    ]) {
      test('rejects misused signing flags $flags', () async {
        final runner = CommandRunner<void>('test', 'test')
          ..addCommand(_buildCommand());
        await expectLater(
          runner.run(['build', ...flags]),
          throwsA(isA<UsageException>()),
        );
      });
    }

    group('signing', () {
      late List<String> events;

      Future<void> build(List<String> args) {
        final application = testApplication();
        final runner = CommandRunner<void>('xcross', 'test')
          ..addCommand(
            FlutterBuildCommand.withSeams(
              application.runtime,
              application.pymd,
              pack: (options) async => const PackResult(
                outputPath: 'build/Runner.app',
                bundleId: 'dev.example.app',
              ),
              sign:
                  ({
                    required appPath,
                    required bundleId,
                    required projectRoot,
                  }) async {
                    events.add('sign:$appPath:$bundleId');
                    return 'XCR-T.$bundleId';
                  },
              packageIpa: (appPath) async {
                events.add('ipa:$appPath');
                return 'build/Runner.ipa';
              },
              signDistribution:
                  ({
                    required appPath,
                    required bundleId,
                    required method,
                  }) async {
                    events.add('dist:${method.cliName}:$appPath:$bundleId');
                    return bundleId;
                  },
            ),
          );
        return runner.run(['build', ...args]);
      }

      setUp(() => events = []);

      test('--sign signs the app before packaging the ipa', () async {
        await build(['--ipa', '--sign', '-u', '00008030-001A2B3C4D5E6F70']);
        expect(events, [
          'sign:build/Runner.app:dev.example.app',
          'ipa:build/Runner.app',
        ]);
      });

      test('without --sign the bundle is not signed', () async {
        await build(['--ipa']);
        expect(events, ['ipa:build/Runner.app']);
      });

      test('rejects a malformed UDID before building', () async {
        await expectLater(
          build(['--sign', '-u', 'not-a-udid']),
          throwsA(isA<XcrossError>()),
        );
        expect(events, isEmpty);
      });

      test('--export-method app-store signs with the real id', () async {
        await build(['--release', '--ipa', '--export-method', 'app-store']);
        expect(events, [
          'dist:app-store:build/Runner.app:dev.example.app',
          'ipa:build/Runner.app',
        ]);
      });

      for (final args in [
        ['--release', '--sign', '--export-method', 'app-store'],
        ['--profile', '--export-method', 'ad-hoc'],
        ['--export-method', 'ad-hoc'],
      ]) {
        test('distribution signs once for $args', () async {
          await build(args);
          expect(events, hasLength(1));
          expect(events.single, startsWith('dist:'));
        });
      }

      test("--export-method development keeps today's behaviour", () async {
        await build(['--ipa', '--export-method', 'development']);
        expect(events, ['ipa:build/Runner.app']);
      });

      for (final (args, message) in [
        (['--export-method', 'app-store'], 'needs a release build (--release)'),
        (
          ['--release', '--export-method', 'app-store', '-u', '0000'],
          'do not apply',
        ),
        (['--export-method', 'ad-hoc', '-d', 'phone'], 'do not apply'),
        (
          ['--export-method', 'ad-hoc', '--target-platform', 'simulator'],
          'iphone builds only',
        ),
        (['--export-method', 'enterprise'], 'enterprise'),
      ]) {
        test('rejects $args before building', () async {
          await expectLater(
            build(args),
            throwsA(
              isA<UsageException>().having(
                (error) => error.message,
                'message',
                contains(message),
              ),
            ),
          );
          expect(events, isEmpty);
        });
      }
    });

    test('--sign with device selectors parses', () {
      final results = command.argParser.parse([
        '--sign',
        '-d',
        'phone',
        '-u',
        '0000',
      ]);
      expect(results.flag('sign'), isTrue);
      expect(results.option('device-id'), 'phone');
      expect(results.option('udid'), '0000');
    });

    test('defaults: target/pub inherited, ipa off', () {
      final results = command.argParser.parse([]);
      expect(results.flag('sign'), isFalse);
      expect(results.option('target'), 'lib/main.dart');
      expect(results.flag('pub'), isTrue);
      expect(results.flag('ipa'), isFalse);
      expect(results.option('export-method'), 'development');
    });

    // Regression check: `pub` is declared with defaultsTo: true and no
    // negatable: false, so --no-pub must keep working to let a debug/CI
    // build skip `flutter pub get`.
    test('--no-pub disables pub', () {
      final results = command.argParser.parse(['--no-pub']);
      expect(results.flag('pub'), isFalse);
    });

    test('-D is repeatable for dart-define', () {
      final results = command.argParser.parse(['-D', 'A=1', '-D', 'B=2']);
      expect(results.multiOption('dart-define'), ['A=1', 'B=2']);
    });

    test('--dart-define-from-file collects file paths', () {
      final results = command.argParser.parse([
        '--dart-define-from-file',
        'defines.json',
      ]);
      expect(results.multiOption('dart-define-from-file'), ['defines.json']);
    });

    test('--build-name and --build-number set version fields', () {
      final results = command.argParser.parse([
        '--build-name',
        '2.1.0',
        '--build-number',
        '7',
      ]);
      expect(results.option('build-name'), '2.1.0');
      expect(results.option('build-number'), '7');
    });

    test('-i sets the ipa flag', () {
      final results = command.argParser.parse(['-i']);
      expect(results.flag('ipa'), isTrue);
    });

    test('-t and --flavor override target and set flavor', () {
      final results = command.argParser.parse([
        '-t',
        'lib/other.dart',
        '--flavor',
        'dev',
      ]);
      expect(results.option('target'), 'lib/other.dart');
      expect(results.option('flavor'), 'dev');
    });
  });

  group('FlutterInstallCommand', () {
    late List<FlutterBuildOptions> packed;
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

    Future<void> run(List<String> args) {
      final application = testApplication();
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          FlutterInstallCommand.withSeams(
            application.runtime,
            application.pymd,
            pack: (options) async {
              packed.add(options);
              return const PackResult(
                outputPath: 'build/Runner.app',
                bundleId: 'dev.example.app',
              );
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
                  return (bundleId: bundleId, deviceName: 'Test iPhone');
                },
          ),
        );
      return runner.run(['install', ...args]);
    }

    setUp(() {
      packed = [];
      installed = [];
    });

    test('defaults to release AOT build and installs on device', () async {
      await run([]);

      expect(packed.single.buildMode, FlutterBuildMode.release);
      expect(installed.single.appPath, 'build/Runner.app');
      expect(installed.single.bundleId, 'dev.example.app');
      expect(installed.single.selector, isNull);
      expect(installed.single.mode, DeviceSearchMode.all);
    });

    test('supports --profile, --udid, and --usb', () async {
      await run(['--profile', '-u', 'ABCD1234', '--usb']);

      expect(packed.single.buildMode, FlutterBuildMode.profile);
      expect(installed.single.selector, 'ABCD1234');
      expect(installed.single.mode, DeviceSearchMode.usb);
    });

    test('--udid wins over --device-id and --wifi selects wireless', () async {
      await run(['-d', 'iPhone', '-u', 'UDID1234', '--wifi']);

      expect(installed.single.selector, 'UDID1234');
      expect(installed.single.mode, DeviceSearchMode.wifi);
    });

    test('rejects multiple build mode flags', () async {
      await expectLater(
        run(['--release', '--profile']),
        throwsA(
          isA<UsageException>().having(
            (e) => e.message,
            'message',
            'Choose only one of --debug, --profile or --release.',
          ),
        ),
      );
    });

    test('rejects --app combined with a build mode flag', () async {
      await expectLater(
        run(['--app', 'build/Runner.app', '--release']),
        throwsA(
          isA<UsageException>().having(
            (e) => e.message,
            'message',
            '--debug, --profile, and --release cannot be used with --app.',
          ),
        ),
      );
    });

    test('--app installs a prebuilt bundle without rebuilding', () async {
      final application = testApplication();
      const appDir = '/tmp/xcross-test/Runner.app';
      application.runtime.host.fileSystem
          .directory(appDir)
          .createSync(recursive: true);
      application.runtime.host.fileSystem
          .file('$appDir/Info.plist')
          .writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key>
  <string>dev.example.prebuilt</string>
</dict>
</plist>
''');
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          FlutterInstallCommand.withSeams(
            application.runtime,
            application.pymd,
            pack: (options) async {
              packed.add(options);
              return const PackResult(outputPath: 'unused', bundleId: 'unused');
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
                  return (bundleId: bundleId, deviceName: 'Test iPhone');
                },
          ),
        );

      await runner.run(['install', '--app', appDir]);

      expect(packed, isEmpty);
      expect(installed.single.appPath, appDir);
      expect(installed.single.bundleId, 'dev.example.prebuilt');
    });

    test('--app rejects a missing bundle directory', () async {
      await expectLater(
        run(['--app', '/nonexistent/Runner.app']),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('--app must point to an existing .app directory'),
          ),
        ),
      );
    });
  });

  group('AuthCommand', () {
    late Command<void> command;

    setUp(
      () => command = AuthCommand(
        commandPrompt: TestCommandPrompt(),
        log: testLog(),
        hostServices: testRuntime().appleHostServices,
        createHttpClient: testRuntime().createAppleHttpClient,
      ),
    );

    test('exposes all six option names', () {
      final options = command.argParser.options;
      expect(
        options.keys,
        containsAll([
          'issuer-id',
          'key-id',
          'private-key',
          'apple-id',
          'password',
          'anisette-url',
        ]),
      );
    });

    test('apple-id wasParsed is false by default and true when set', () {
      expect(command.argParser.parse([]).wasParsed('apple-id'), isFalse);
      expect(
        command.argParser.parse(['--apple-id', 'a@b.c']).wasParsed('apple-id'),
        isTrue,
      );
    });
  });

  group('XcrossCli global -v', () {
    test('-v sets the verbose flag on the runner', () {
      final results = XcrossCli.buildRunner(
        testApplication(),
        configTerminal: TestTerminal(),
      ).argParser.parse(['-v']);
      expect(results.flag('verbose'), isTrue);
    });

    test('verbose is accepted after the flutter build command', () {
      final results = XcrossCli.buildRunner(
        testApplication(),
        configTerminal: TestTerminal(),
      ).argParser.parse(['flutter', 'build', '--verbose']);
      expect(results.flag('verbose'), isTrue);
      expect(results.command!.name, 'flutter');
      expect(results.command!.command!.name, 'build');
    });
  });
}

FlutterBuildCommand<LinuxHostInterface> _buildCommand() =>
    FlutterBuildCommand(testRuntime(), testApplication().pymd);
