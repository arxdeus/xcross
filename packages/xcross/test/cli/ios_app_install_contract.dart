// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/ios_app_build_command.dart';
import 'package:xcross/src/composition/cli/ios_app_install_command.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/target/iphone/device/device_bundle_signing.dart';

import '../host_operations_fixtures.dart';
import 'runtime_fixture.dart';

/// Exercise the same install contract for each SDK without importing either
/// adapter into the other SDK's tests.
@internal
void checkIosAppInstall(
  String name,
  Command<void> Function(
    XcrossRuntime<LinuxHostInterface> runtime,
    Pymd pymd, {
    required FlutterBuildPack pack,
    required IosAppInstallDevice installDevice,
  })
  create,
) {
  group(name, () {
    late List<FlutterBuildOptions> packed;
    late List<IosAppInstallCall> installed;

    late FixtureMappedFileSystem fs;

    Future<void> run(List<String> args) {
      final application = testApplication(fileSystem: fs);
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          create(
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
                  installed.add(
                    IosAppInstallCall(
                      appPath: appPath,
                      bundleId: bundleId,
                      selector: selector,
                      mode: mode,
                    ),
                  );
                  return DeviceInstallResult(
                    bundleId: bundleId,
                    deviceName: 'Test iPhone',
                  );
                },
          ),
        );
      return runner.run(['install', ...args]);
    }

    setUp(() async {
      final temp = await Directory.systemTemp.createTemp('dn-install-');
      addTearDown(() => temp.delete(recursive: true));
      fs = FixtureMappedFileSystem(temp);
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

    test('forwards debug build arguments to the project packer', () async {
      await run([
        '--debug',
        '--target=lib/other.dart',
        '--no-pub',
        '--dart-define=ACTIVE=1',
      ]);
      expect(packed.single.buildMode, FlutterBuildMode.debug);
      expect(packed.single.target, 'lib/other.dart');
      expect(packed.single.pub, isFalse);
      expect(packed.single.dartDefines, contains('ACTIVE=1'));
    });

    test(
      'rejects positional input before reading defines without echoing it',
      () async {
        await expectLater(
          run(['private.app', '--dart-define-from-file=missing.json']),
          throwsA(
            isA<UsageException>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('--app'),
                contains('--target'),
                isNot(contains('private.app')),
              ),
            ),
          ),
        );
        expect(fs.touched, isEmpty);
        expect(packed, isEmpty);
        expect(installed, isEmpty);
      },
    );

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
      const appDir = '/fixture/Runner.app';
      fs.directory(appDir).createSync(recursive: true);
      fs.file('$appDir/Info.plist').writeAsStringSync('''
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.example.prebuilt</string>
</dict></plist>
''');
      await run([
        '--app',
        appDir,
        '-d',
        'Phone',
        '--device-connection=wireless',
      ]);
      expect(installed.single.selector, 'Phone');
      expect(installed.single.mode, DeviceSearchMode.wifi);
      expect(packed, isEmpty);
      expect(installed.single.appPath, appDir);
      expect(installed.single.bundleId, 'dev.example.prebuilt');
    });

    test('--app requires a bundle identifier before signing', () async {
      const appDir = '/fixture/Incomplete.app';
      fs.directory(appDir).createSync(recursive: true);
      fs
          .file('$appDir/Info.plist')
          .writeAsStringSync('<plist version="1.0"><dict></dict></plist>');
      await expectLater(
        run(['--app', appDir]),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('CFBundleIdentifier'),
          ),
        ),
      );
      expect(packed, isEmpty);
      expect(installed, isEmpty);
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
}

@internal
final class IosAppInstallCall {
  const IosAppInstallCall({
    required this.appPath,
    required this.bundleId,
    required this.selector,
    required this.mode,
  });
  final String appPath;
  final String bundleId;
  final String? selector;
  final DeviceSearchMode mode;
}
