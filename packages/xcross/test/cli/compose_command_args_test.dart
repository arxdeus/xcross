// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:args/command_runner.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/compose_build_command.dart';
import 'package:xcross/src/composition/cli/compose_command.dart';
import 'package:xcross/src/composition/cli/compose_install_command.dart';
import 'package:xcross/src/composition/cli/compose_run_command.dart';
import 'package:xcross/src/composition/cli/compose_setup_command.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/shared/compose/models/compose_build_options.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/target/iphone/device/core_device_launch_profile.dart';
import 'package:xcross/src/target/iphone/device/device_bundle_signing.dart';

import '../log_fixture.dart';
import 'runtime_fixture.dart';

void main() {
  group('ComposeCommand', () {
    test('is registered by the top-level runner', () {
      expect(
        XcrossCli.buildRunner(
          testApplication(),
          configTerminal: TestTerminal(),
        ).commands.keys,
        contains('compose'),
      );
    });

    test('top-level description covers Flutter and Compose Multiplatform', () {
      final runner = XcrossCli.buildRunner(
        testApplication(),
        configTerminal: TestTerminal(),
      );

      expect(runner.description, contains('Flutter'));
      expect(runner.description, contains('Compose Multiplatform'));
      expect(runner.usage, contains('compose'));
      expect(runner.usage, contains('flutter'));
    });

    test('groups build, install, run, and setup', () {
      final application = testApplication();
      expect(
        ComposeCommand(
          application.runtime,
          application.pymd,
          application.sockets,
        ).subcommands.keys,
        containsAll(['build', 'install', 'run', 'setup']),
      );
    });
  });

  group('ComposeBuildCommand', () {
    late Command<void> command;

    setUp(
      () =>
          command = ComposeBuildCommand(testRuntime(), testApplication().pymd),
    );

    test('defaults to debug configuration and ipa off', () {
      final results = command.argParser.parse([]);
      expect(results.option('configuration'), 'debug');
      expect(results.flag('ipa'), isFalse);
      expect(results.flag('framework'), isFalse);
      expect(results.option('target-platform'), 'iphone');
      expect(results.option('entry'), 'auto');
      expect(results.option('ios-app-dir'), isNull);
      expect(results.option('swift-backend'), isNull);
    });

    test('passes --ios-app-dir and --swift-backend to the build', () async {
      final seen = <ComposeBuildOptions>[];
      final command = ComposeBuildCommand.withSeams(
        log: testLog(),
        packOperation:
            ({
              required options,
              required requireRunnableApp,
              required targetPlatform,
            }) async {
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
      final runner = CommandRunner<void>('xcross', 'test')..addCommand(command);

      await runner.run([
        'build',
        '--ios-app-dir',
        'app/iosApp',
        '--swift-backend',
        'swiftbuild',
      ]);

      expect(seen.single.iosAppDir, 'app/iosApp');
      expect(seen.single.swiftBackend, 'swiftbuild');
    });

    test('parses --entry', () {
      expect(
        command.argParser.parse(['--entry', 'swift']).option('entry'),
        'swift',
      );
      expect(
        command.argParser.parse(['--entry', 'kotlin']).option('entry'),
        'kotlin',
      );
      expect(
        () => command.argParser.parse(['--entry', 'bogus']),
        throwsFormatException,
      );
    });

    test('passes --framework through as a framework-only build', () async {
      final seen = <ComposeBuildOptions>[];
      final command = ComposeBuildCommand.withSeams(
        log: testLog(),
        packOperation:
            ({
              required options,
              required requireRunnableApp,
              required targetPlatform,
            }) async {
              seen.add(options);
              return const PackResult(
                outputPath: 'build/xcross-ios/Shared.framework',
                bundleId: 'dev.example.demo',
                kind: PackOutputKind.framework,
              );
            },
        packageIpa: (_) async => throw StateError('unexpected IPA'),
        sign: _unexpectedSign,
        logDone: (_) {},
      );
      final runner = CommandRunner<void>('xcross', 'test')..addCommand(command);

      await runner.run(['build', '--framework']);

      expect(seen.single.frameworkOnly, isTrue);
      expect(seen.single.ipa, isFalse);
    });

    test('accepts configuration, bundle id, app name, and ipa', () {
      final results = command.argParser.parse([
        '--configuration',
        'release',
        '--bundle-id',
        'dev.example.app',
        '--app-name',
        'Demo',
        '--ipa',
      ]);
      expect(results.option('configuration'), 'release');
      expect(results.option('bundle-id'), 'dev.example.app');
      expect(results.option('app-name'), 'Demo');
      expect(results.flag('ipa'), isTrue);
    });

    test(
      'passes simulator target and rejects simulator IPA before packing',
      () async {
        final seen = <ComposeBuildOptions>[];
        final targets = <String>[];
        final command = ComposeBuildCommand.withSeams(
          log: testLog(),
          packOperation:
              ({
                required options,
                required requireRunnableApp,
                required targetPlatform,
              }) async {
                seen.add(options);
                targets.add(targetPlatform);
                return const PackResult(
                  outputPath: 'build/xcross-ios-simulator/Demo.app',
                  bundleId: 'dev.example.demo',
                );
              },
          packageIpa: (_) async => throw StateError('unexpected IPA'),
          sign: _unexpectedSign,
          logDone: (_) {},
        );
        final runner = CommandRunner<void>('xcross', 'test')
          ..addCommand(command);
        await runner.run(['build', '--target-platform', 'simulator']);
        expect(targets, ['simulator']);
        expect(seen, hasLength(1));
        final reject = CommandRunner<void>('xcross', 'test')
          ..addCommand(
            ComposeBuildCommand(testRuntime(), testApplication().pymd),
          );
        await expectLater(
          reject.run(['build', '--target-platform', 'simulator', '--ipa']),
          throwsA(isA<XcrossError>()),
        );
      },
    );

    test('packages ipa only for app output and logs the ipa path', () async {
      final writes = <String>[];
      final seenOptions = <ComposeBuildOptions>[];
      final command = ComposeBuildCommand.withSeams(
        log: testLog(),
        packOperation:
            ({
              required options,
              required requireRunnableApp,
              required targetPlatform,
            }) async {
              seenOptions.add(options);
              return const PackResult(
                outputPath: 'build/Demo.app',
                bundleId: 'dev.example.demo',
              );
            },
        packageIpa: (appPath) async {
          writes.add('ipa:$appPath');
          return 'build/Demo.ipa';
        },
        sign: _unexpectedSign,
        logDone: writes.add,
      );
      final runner = CommandRunner<void>('xcross', 'test')..addCommand(command);

      await runner.run(['build', '--ipa']);

      expect(seenOptions.single.configuration, ComposeConfiguration.debug);
      expect(seenOptions.single.ipa, isTrue);
      expect(writes, [
        'ipa:build/Demo.app',
        startsWith('Wrote unsigned build/Demo.ipa'),
      ]);
    });

    test('signs the app before packaging the ipa', () async {
      final writes = <String>[];
      final command = ComposeBuildCommand.withSeams(
        log: testLog(),
        packOperation:
            ({
              required options,
              required requireRunnableApp,
              required targetPlatform,
            }) async => const PackResult(
              outputPath: 'build/Demo.app',
              bundleId: 'dev.example.demo',
            ),
        packageIpa: (appPath) async {
          writes.add('ipa:$appPath');
          return 'build/Demo.ipa';
        },
        sign:
            ({
              required appPath,
              required bundleId,
              required projectRoot,
              required udid,
              required deviceSelector,
            }) async {
              writes.add('sign:$appPath:$bundleId:$udid:$deviceSelector');
              return 'XCR-T.$bundleId';
            },
        logDone: writes.add,
      );
      final runner = CommandRunner<void>('xcross', 'test')..addCommand(command);

      await runner.run([
        'build',
        '--ipa',
        '--sign',
        '-u',
        '00008030-001A2B3C4D5E6F70',
      ]);

      expect(writes, [
        'sign:build/Demo.app:dev.example.demo:00008030-001A2B3C4D5E6F70:null',
        'ipa:build/Demo.app',
        'Wrote build/Demo.ipa (signed as XCR-T.dev.example.demo)',
      ]);
    });

    test(
      '--export-method app-store signs a release build, then packages',
      () async {
        final writes = <String>[];
        final command = ComposeBuildCommand.withSeams(
          log: testLog(),
          packOperation:
              ({
                required options,
                required requireRunnableApp,
                required targetPlatform,
              }) async => const PackResult(
                outputPath: 'build/Demo.app',
                bundleId: 'dev.example.demo',
              ),
          packageIpa: (appPath) async {
            writes.add('ipa:$appPath');
            return 'build/Demo.ipa';
          },
          sign: _unexpectedSign,
          signDistribution:
              ({required appPath, required bundleId, required method}) async {
                writes.add('dist:${method.cliName}:$appPath:$bundleId');
                return bundleId;
              },
          logDone: writes.add,
        );
        final runner = CommandRunner<void>('xcross', 'test')
          ..addCommand(command);

        await runner.run([
          'build',
          '--configuration',
          'release',
          '--ipa',
          '--export-method',
          'app-store',
        ]);

        expect(writes, [
          'dist:app-store:build/Demo.app:dev.example.demo',
          'ipa:build/Demo.app',
          'Wrote build/Demo.ipa (signed as dev.example.demo)',
        ]);
      },
    );

    for (final flags in [
      ['--export-method', 'app-store'],
      ['--export-method', 'ad-hoc', '-u', '00008030-001A2B3C4D5E6F70'],
      ['--export-method', 'ad-hoc', '--framework'],
      ['--export-method', 'ad-hoc', '--target-platform', 'simulator'],
    ]) {
      test('rejects distribution flags $flags', () async {
        final runner = CommandRunner<void>('xcross', 'test')
          ..addCommand(
            ComposeBuildCommand(testRuntime(), testApplication().pymd),
          );
        await expectLater(
          runner.run(['build', ...flags]),
          throwsA(isA<UsageException>()),
        );
      });
    }

    test('rejects a malformed UDID before building', () async {
      final runner = CommandRunner<void>(
        'xcross',
        'test',
      )..addCommand(ComposeBuildCommand(testRuntime(), testApplication().pymd));
      await expectLater(
        runner.run(['build', '--sign', '-u', 'not-a-udid']),
        throwsA(isA<XcrossError>()),
      );
    });

    for (final flags in [
      ['-d', 'phone'],
      ['--sign', '--framework'],
      ['--sign', '--target-platform', 'simulator'],
    ]) {
      test('rejects misused signing flags $flags', () async {
        final runner = CommandRunner<void>('xcross', 'test')
          ..addCommand(
            ComposeBuildCommand(testRuntime(), testApplication().pymd),
          );
        await expectLater(
          runner.run(['build', ...flags]),
          throwsA(isA<UsageException>()),
        );
      });
    }

    test('does not package ipa for framework output', () async {
      final writes = <String>[];
      final command = ComposeBuildCommand.withSeams(
        log: testLog(),
        packOperation:
            ({
              required options,
              required requireRunnableApp,
              required targetPlatform,
            }) async => const PackResult(
              outputPath: 'build/Shared.framework',
              bundleId: 'dev.example.demo',
              kind: PackOutputKind.framework,
            ),
        packageIpa: (appPath) async {
          writes.add('unexpected-ipa:$appPath');
          return 'build/Demo.ipa';
        },
        sign: _unexpectedSign,
        logDone: writes.add,
      );
      final runner = CommandRunner<void>('xcross', 'test')..addCommand(command);

      await runner.run(['build', '--ipa']);

      expect(writes, ['Wrote build/Shared.framework']);
    });
  });

  group('ComposeInstallCommand', () {
    late List<
      ({
        ComposeBuildOptions options,
        bool requireRunnableApp,
        String targetPlatform,
      })
    >
    packed;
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

    Future<void> run(
      List<String> args, {
      PackResult packResult = const PackResult(
        outputPath: 'build/xcross-ios/Demo.app',
        bundleId: 'dev.example.demo',
      ),
    }) {
      final application = testApplication();
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          ComposeInstallCommand.withSeams(
            application.runtime,
            application.pymd,
            packOperation:
                ({
                  required options,
                  required requireRunnableApp,
                  required targetPlatform,
                }) async {
                  packed.add((
                    options: options,
                    requireRunnableApp: requireRunnableApp,
                    targetPlatform: targetPlatform,
                  ));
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

    setUp(() {
      packed = [];
      installed = [];
    });

    test('defaults to release configuration and installs on device', () async {
      await run([]);

      expect(packed.single.options.configuration, ComposeConfiguration.release);
      expect(packed.single.options.swiftBackend, isNull);
      expect(packed.single.options.entry, ComposeEntryPreference.auto);
      expect(packed.single.requireRunnableApp, isTrue);
      expect(packed.single.targetPlatform, 'iphone');
      expect(installed.single.appPath, 'build/xcross-ios/Demo.app');
      expect(installed.single.bundleId, 'dev.example.demo');
      expect(installed.single.selector, isNull);
      expect(installed.single.mode, DeviceSearchMode.all);
    });

    test('passes compose build and device options through', () async {
      await run([
        '--configuration',
        'debug',
        '--bundle-id',
        'dev.example.custom',
        '--app-name',
        'CustomApp',
        '--entry',
        'swift',
        '--ios-app-dir',
        'mobile/iosApp',
        '--swift-backend',
        'swiftbuild',
        '-u',
        'ABCD1234',
        '--usb',
      ]);

      expect(packed.single.options.configuration, ComposeConfiguration.debug);
      expect(packed.single.options.bundleId, 'dev.example.custom');
      expect(packed.single.options.appName, 'CustomApp');
      expect(packed.single.options.entry, ComposeEntryPreference.swift);
      expect(packed.single.options.iosAppDir, 'mobile/iosApp');
      expect(packed.single.options.swiftBackend, 'swiftbuild');
      expect(installed.single.selector, 'ABCD1234');
      expect(installed.single.mode, DeviceSearchMode.usb);
    });

    test('--udid wins over --device-id and --wifi selects wireless', () async {
      await run(['-d', 'iPhone', '-u', 'UDID1234', '--wifi']);

      expect(installed.single.selector, 'UDID1234');
      expect(installed.single.mode, DeviceSearchMode.wifi);
    });

    test('rejects framework-only KMP builds', () async {
      await expectLater(
        run(
          [],
          packResult: const PackResult(
            outputPath: 'build/xcross-ios/Shared.framework',
            bundleId: 'dev.example.demo',
            kind: PackOutputKind.framework,
          ),
        ),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('needs an app, but this project built a framework'),
          ),
        ),
      );
      expect(installed, isEmpty);
    });

    for (final flags in [
      ['--app', 'build/Demo.app', '--configuration', 'debug'],
      ['--app', 'build/Demo.app', '--app-name', 'Demo'],
      ['--app', 'build/Demo.app', '--entry', 'swift'],
      ['--app', 'build/Demo.app', '--ios-app-dir', 'iosApp'],
      ['--app', 'build/Demo.app', '--swift-backend', 'swiftbuild'],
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

    test('--app installs a prebuilt bundle without rebuilding', () async {
      final application = testApplication();
      const appDir = '/tmp/xcross-test/Demo.app';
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
          ComposeInstallCommand.withSeams(
            application.runtime,
            application.pymd,
            packOperation:
                ({
                  required options,
                  required requireRunnableApp,
                  required targetPlatform,
                }) async {
                  packed.add((
                    options: options,
                    requireRunnableApp: requireRunnableApp,
                    targetPlatform: targetPlatform,
                  ));
                  return const PackResult(
                    outputPath: 'unused',
                    bundleId: 'unused',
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
                  return DeviceInstallResult(
                    bundleId: bundleId,
                    deviceName: 'Test iPhone',
                  );
                },
          ),
        );

      await runner.run(['install', '--app', appDir]);

      expect(packed, isEmpty);
      expect(installed.single.appPath, appDir);
      expect(installed.single.bundleId, 'dev.example.prebuilt');
    });

    test('--app with --bundle-id overrides Info.plist bundle id', () async {
      final application = testApplication();
      const appDir = '/tmp/xcross-test/DemoOverride.app';
      application.runtime.host.fileSystem
          .directory(appDir)
          .createSync(recursive: true);
      application.runtime.host.fileSystem
          .file('$appDir/Info.plist')
          .writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key>
  <string>dev.example.original</string>
</dict>
</plist>
''');
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          ComposeInstallCommand.withSeams(
            application.runtime,
            application.pymd,
            packOperation:
                ({
                  required options,
                  required requireRunnableApp,
                  required targetPlatform,
                }) async => throw StateError('unexpected pack'),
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

      await runner.run([
        'install',
        '--app',
        appDir,
        '--bundle-id',
        'dev.example.override',
      ]);

      expect(installed.single.bundleId, 'dev.example.override');
    });

    test('--app rejects a missing bundle directory', () async {
      await expectLater(
        run(['--app', '/nonexistent/Demo.app']),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('--app must point to an existing .app directory'),
          ),
        ),
      );
    });

    test('--app rejects a bundle without Info.plist', () async {
      final application = testApplication();
      const appDir = '/tmp/xcross-test/NoPlist.app';
      application.runtime.host.fileSystem
          .directory(appDir)
          .createSync(recursive: true);
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          ComposeInstallCommand.withSeams(
            application.runtime,
            application.pymd,
            packOperation:
                ({
                  required options,
                  required requireRunnableApp,
                  required targetPlatform,
                }) async => throw StateError('unexpected pack'),
            installDevice:
                ({
                  required appPath,
                  required bundleId,
                  required projectRoot,
                  required selector,
                  required mode,
                }) async => throw StateError('unexpected install'),
          ),
        );

      await expectLater(
        runner.run(['install', '--app', appDir]),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('Missing Info.plist'),
          ),
        ),
      );
    });
  });

  group('ComposeRunCommand', () {
    late Command<void> command;

    setUp(() {
      final application = testApplication();
      command = ComposeRunCommand(
        application.runtime,
        application.pymd,
        sockets: application.sockets,
      );
    });

    test('parses --entry with auto default', () {
      expect(command.argParser.parse([]).option('entry'), 'auto');
      expect(
        command.argParser.parse(['--entry', 'kotlin']).option('entry'),
        'kotlin',
      );
    });

    test('parses --ios-app-dir', () {
      expect(command.argParser.parse([]).option('ios-app-dir'), isNull);
      expect(
        command.argParser
            .parse(['--ios-app-dir', 'mobile/ios'])
            .option('ios-app-dir'),
        'mobile/ios',
      );
    });

    test('supports Flutter-compatible device connection options', () {
      final results = command.argParser.parse([
        '-d',
        'iPhone',
        '-u',
        'UDID',
        '--usb',
        '--wifi',
        '--device-connection',
        'wireless',
      ]);
      expect(results.option('device-id'), 'iPhone');
      expect(results.option('udid'), 'UDID');
      expect(results.flag('usb'), isTrue);
      expect(results.flag('wifi'), isTrue);
      expect(results.option('device-connection'), 'wireless');
    });

    test('-a app arguments are repeatable and verbose is accepted', () {
      final results = command.argParser.parse([
        '-a',
        'one',
        '--app-argument',
        'two',
        '-v',
      ]);
      expect(results.multiOption('app-argument'), ['one', 'two']);
      expect(results.flag('verbose'), isTrue);
    });

    test(
      'builds a runnable app and launches through native CoreDevice profile',
      () async {
        PackResult? launchedPack;
        final launchedSelectors = <String?>[];
        final launchedModes = <DeviceSearchMode>[];
        final launchedProfiles = <CoreDeviceLaunchProfile>[];
        final seenRequireRunnable = <bool>[];
        final command = ComposeRunCommand.withSeams(
          projectRoot: '/test/project',
          log: testLog(),
          files: testRuntime().host.fileSystem,
          packOperation:
              ({
                required options,
                required requireRunnableApp,
                required targetPlatform,
              }) async {
                seenRequireRunnable.add(requireRunnableApp);
                return const PackResult(
                  outputPath: 'build/Demo.app',
                  bundleId: 'dev.example.demo',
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
                launchedPack = pack;
                launchedSelectors.add(selector);
                launchedModes.add(mode);
                launchedProfiles.add(launchProfile);
              },
        );
        final runner = CommandRunner<void>('xcross', 'test')
          ..addCommand(command);

        await runner.run([
          'run',
          '-u',
          'UDID',
          '--device-connection',
          'attached',
          '-a',
          'one',
          '-a',
          'two',
        ]);

        expect(seenRequireRunnable, [true]);
        expect(launchedPack?.outputPath, 'build/Demo.app');
        expect(launchedSelectors, ['UDID']);
        expect(launchedModes, [DeviceSearchMode.usb]);
        expect(launchedProfiles.single.arguments, ['one', 'two']);
        expect(
          launchedProfiles.single.argumentsForLaunch(
            isDap: true,
            vmServiceBindAddress: '0.0.0.0',
          ),
          ['one', 'two'],
        );
      },
    );
  });

  group('ComposeRunCommand build options', () {
    test('passes the bundle id and Swift backend to the build', () async {
      final seen = <ComposeBuildOptions>[];
      Future<void> run(List<String> args) {
        final command = ComposeRunCommand.withSeams(
          projectRoot: '/test/project',
          log: testLog(),
          files: testRuntime().host.fileSystem,
          packOperation:
              ({
                required options,
                required requireRunnableApp,
                required targetPlatform,
              }) async {
                seen.add(options);
                return const PackResult(
                  outputPath: 'build/Demo.app',
                  bundleId: 'sg.example.app',
                );
              },
          runDevice:
              ({
                required pack,
                required selector,
                required mode,
                required launchProfile,
                onRestartRequested,
              }) async {},
        );
        return (CommandRunner<void>(
          'xcross',
          'test',
        )..addCommand(command)).run(args);
      }

      await run([
        'run',
        '--bundle-id',
        'sg.example.app',
        '--swift-backend',
        'swiftbuild',
      ]);
      await run(['run']);

      expect(seen.map((o) => o.bundleId), ['sg.example.app', null]);
      expect(seen.map((o) => o.swiftBackend), ['swiftbuild', null]);
    });
  });

  group('ComposeSetupCommand', () {
    late Command<void> command;

    setUp(() => command = ComposeSetupCommand(testRuntime()));

    test('accepts check and force flags', () {
      final results = command.argParser.parse(['--check', '--force']);
      expect(results.flag('check'), isTrue);
      expect(results.flag('force'), isTrue);
    });

    test(
      '--check reports every resolver problem without ensuring toolchains',
      () async {
        final command = ComposeSetupCommand.withSeams(
          log: testLog(),
          problems: () async => const ['missing java', 'missing swiftc'],
          ensure: ({required force}) {
            throw StateError('ensure must not run during --check');
          },
          logDone: (_) {},
        );
        final runner = CommandRunner<void>('xcross', 'test')
          ..addCommand(command);

        await expectLater(
          runner.run(['setup', '--check']),
          throwsA(
            isA<XcrossError>()
                .having(
                  (error) => error.message,
                  'message',
                  contains('missing java'),
                )
                .having(
                  (error) => error.message,
                  'message',
                  contains('missing swiftc'),
                ),
          ),
        );
      },
    );
  });
}

Future<String> _unexpectedSign({
  required String appPath,
  required String bundleId,
  required String? projectRoot,
  required String? udid,
  required String? deviceSelector,
}) => throw StateError('unexpected sign of $appPath');
