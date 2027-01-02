// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:args/command_runner.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/compose_run_command.dart';
import 'package:xcross/src/composition/cli/flutter_run_command.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/target/iphone/device/core_device_launch_profile.dart';
import 'package:xcross/src/target/iphone/device/device_backend.dart';
import 'package:xcross/src/target/iphone/device/device_run_operation.dart';

import '../device/test_log_output.dart';
import 'runtime_fixture.dart';

@internal
final class RecordingDeviceBackend implements DeviceBackend {
  RecordingDeviceBackend(this.events, this.device);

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

void main() {
  const pack = PackResult(outputPath: 'build/App.app', bundleId: 'app.test');
  const phone = Device(name: 'Phone', udid: 'U1', type: ConnectionType.usb);

  DeviceRunOperation recordingOperation(List<String> events) =>
      DeviceRunOperation(
        log: testLog(),
        backend: RecordingDeviceBackend(events, phone),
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

  test('Flutter run stops before building when precheck fails', () async {
    final events = <String>[];
    final application = testApplication();
    final runner = CommandRunner<void>('xcross', 'test')
      ..addCommand(
        FlutterRunCommand.withSeams(
          application.runtime,
          application.pymd,
          sockets: application.sockets,
          precheck: ({required mode, selector}) {
            events.add('precheck:$selector');
            return Future.error(
              XcrossError('[device.ios_unsupported] Phone runs iOS 16.'),
            );
          },
          pack: (_) async {
            events.add('build');
            return pack;
          },
          runDevice:
              ({
                required pack,
                required selector,
                required mode,
                required launchProfile,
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
    'Flutter run executes precheck -> build -> run reusing PrecheckedDevice',
    () async {
      final events = <String>[];
      final application = testApplication();
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          FlutterRunCommand.withSeams(
            application.runtime,
            application.pymd,
            sockets: application.sockets,
            deviceOperation: () async => recordingOperation(events),
            pack: (_) async {
              events.add('build');
              return pack;
            },
          ),
        );

      await runner.run(['run', '--release', '-d', 'U1']);
      expect(events, [
        'resolveDevice:U1',
        'osMajor:U1',
        'build',
        'install:U1',
        'terminate:U1',
        'launch:U1',
      ]);
    },
  );

  test('Compose run does not build when precheck fails', () async {
    final events = <String>[];
    final runner = CommandRunner<void>('xcross', 'test')
      ..addCommand(
        ComposeRunCommand.withSeams(
          log: testLog(),
          files: testRuntime().host.fileSystem,
          projectRoot: '/test/project',
          precheck: ({required mode, selector}) {
            events.add('precheck');
            return Future.error(
              XcrossError('[device.ios_unsupported] Phone runs iOS 16.'),
            );
          },
          packOperation:
              ({
                required options,
                required requireRunnableApp,
                required targetPlatform,
              }) async {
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

    await expectLater(runner.run(['run']), throwsA(isA<XcrossError>()));
    expect(events, ['precheck']);
  });

  test(
    'Compose run executes precheck -> build -> run reusing PrecheckedDevice',
    () async {
      final events = <String>[];
      final session = ComposeDeviceSession();
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          ComposeRunCommand.withDeviceOperation(
            log: testLog(),
            files: testRuntime().host.fileSystem,
            projectRoot: '/test/project',
            session: session,
            resolveOperation: () async => recordingOperation(events),
            packOperation:
                ({
                  required options,
                  required requireRunnableApp,
                  required targetPlatform,
                }) async {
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
    'ComposeDeviceSession clears prechecked after first run so watch restarts resolve fresh',
    () async {
      final events = <String>[];
      final session = ComposeDeviceSession();
      final operation = recordingOperation(events);
      const profile = CoreDeviceLaunchProfile.native();

      final prechecked = await session.precheck(
        resolveOperation: () async => operation,
        mode: DeviceSearchMode.usb,
        selector: 'U1',
      );
      expect(prechecked.device, phone);
      expect(session.prechecked, same(prechecked));

      await session.run(
        resolveOperation: () async => operation,
        pack: pack,
        selector: 'U1',
        mode: DeviceSearchMode.usb,
        launchProfile: profile,
      );
      expect(session.prechecked, isNull);
      expect(events, [
        'resolveDevice:U1',
        'osMajor:U1',
        'install:U1',
        'terminate:U1',
        'launch:U1',
      ]);

      await session.run(
        resolveOperation: () async => operation,
        pack: pack,
        selector: 'U1',
        mode: DeviceSearchMode.usb,
        launchProfile: profile,
      );
      expect(events, [
        'resolveDevice:U1',
        'osMajor:U1',
        'install:U1',
        'terminate:U1',
        'launch:U1',
        'resolveDevice:U1',
        'osMajor:U1',
        'install:U1',
        'terminate:U1',
        'launch:U1',
      ]);
    },
  );
}
