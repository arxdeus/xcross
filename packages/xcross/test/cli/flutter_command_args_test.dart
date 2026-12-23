// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

// Contract tests for the flutter run/build CLI argument parsers: flag names,
// abbreviations, defaults, and allowed-values that would silently break if
// someone typo'd a flag or changed a default. Only exercises the public
// `Command.argParser` seam from package:args — no private state.
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/flutter_build_command.dart';
import 'package:xcross/src/composition/cli/flutter_install_command.dart';
import 'package:xcross/src/composition/cli/flutter_run_command.dart';
import 'package:xcross/src/composition/cli/ios_app_build_command.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/shared/cli/basic/auth_command.dart';
import 'package:xcross/src/shared/errors/build_error.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/flutter/build/dart_plugin_registrant.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/target/iphone/device/core_device_launch_profile.dart';

import '../host_operations_fixtures.dart';
import '../log_fixture.dart';
import 'ios_app_install_contract.dart';
import 'runtime_fixture.dart';

@internal
final class FlutterBackendProbe<T extends PlatformHostInterface>
    extends IosAppBuildCommand<T> {
  FlutterBackendProbe(super.runtime, super.pymd);

  late final String backend;

  @override
  String get description => 'Observe the Flutter plugin build engine.';

  @override
  Future<PackResult> packApp(
    FlutterBuildRuntime<T> buildRuntime,
    String projectRoot,
    FlutterBuildOptions buildOptions,
  ) async {
    backend = buildRuntime.plugins.runtime.backend.name;
    return const PackResult(
      outputPath: 'Runner.app',
      bundleId: 'dev.example.app',
    );
  }
}

void main() {
  for (final (option, engine) in [
    ('native-legacy', 'native'),
    ('swiftbuild', 'swiftbuild'),
  ]) {
    test('flutter build selects $option for the plugin engine', () async {
      final app = testApplication();
      final probe = FlutterBackendProbe(app.runtime, app.pymd);
      final runner = CommandRunner<void>('xcross', 'test')..addCommand(probe);
      await runner.run(['build', '--swift-backend', option]);
      expect(probe.backend, engine);
    });
  }

  test(
    'flutter install rejects --swift-backend with --app before reading it',
    () async {
      final app = testApplication();
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(FlutterInstallCommand(app.runtime, app.pymd));
      await expectLater(
        runner.run([
          'install',
          '--app',
          'missing.app',
          '--swift-backend',
          'swiftbuild',
        ]),
        throwsA(
          isA<UsageException>().having(
            (error) => error.message,
            'message',
            '--swift-backend cannot be used with --app.',
          ),
        ),
      );
    },
  );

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

    test('rejects positional arguments before reading defines', () async {
      await expectLater(
        run(['lib/other.dart', '--dart-define-from-file=missing.json']),
        throwsA(
          isA<UsageException>().having(
            (error) => error.message,
            'message',
            allOf(contains('--target'), isNot(contains('lib/other.dart'))),
          ),
        ),
      );
      expect(packed, isEmpty);
      expect(launched, isEmpty);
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

  for (final registrant in ['file:///app/dart_plugin_registrant.dart', null]) {
    test('debug run hot reloads with registrant $registrant', () async {
      final temp = await Directory.systemTemp.createTemp('flutter-session-');
      addTearDown(() => temp.delete(recursive: true));
      final fs = FixtureMappedFileSystem(temp);
      final application = testApplication(
        fileSystem: fs,
        currentDirectory: '/app',
        environment: const {'FLUTTER_ROOT': '/flutter'},
      );
      for (final path in [
        '/flutter/bin/flutter',
        '/flutter/bin/cache/dart-sdk/bin/snapshots/frontend_server_aot.dart.snapshot',
        '/flutter/bin/cache/artifacts/engine/common/flutter_patched_sdk/platform_strong.dill',
        '/app/.dart_tool/package_config.json',
      ]) {
        fs.file(path)
          ..createSync(recursive: true)
          ..writeAsStringSync('{"configVersion":2,"packages":[]}');
      }
      CoreDeviceLaunchProfile? launched;
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          FlutterRunCommand.withSeams(
            application.runtime,
            application.pymd,
            sockets: application.sockets,
            pack: (_) async => PackResult(
              outputPath: 'build/Runner.app',
              bundleId: 'dev.example.app',
              dartPluginRegistrantUri: registrant,
            ),
            runDevice:
                ({
                  required pack,
                  required selector,
                  required mode,
                  required launchProfile,
                }) async => launched = launchProfile,
          ),
        );
      await runner.run(['run', '--no-pub']);
      expect(
        launched?.hotReload?.frontendOptions,
        DartPluginRegistrant.frontendOptions(registrant),
      );
    }, testOn: '!windows');
  }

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

  checkIosAppInstall('FlutterInstallCommand', FlutterInstallCommand.withSeams);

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
