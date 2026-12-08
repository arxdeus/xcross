// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/process/process_models.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/target/iphone/device/core_device_launch_profile.dart';
import 'package:xcross/src/target/iphone/device/device_backend.dart';
import 'package:xcross/src/target/iphone/device/device_run_operation.dart';
import 'package:xcross/src/target/iphone/device/legacy_device_launcher.dart';

import 'test_log_output.dart';

void main() {
  test(
    'run resolves, installs, terminates exact signed identity, and launches',
    () async {
      final events = <String>[];
      final backend = FakeDeviceBackend(
        device: const Device(
          name: 'Phone',
          udid: 'U1',
          type: ConnectionType.usb,
        ),
        events: events,
      );
      final operation = DeviceRunOperation(
        log: testLog(),
        backend: backend,
        osMajorVersion: (_) async => 17,
        terminate: ({required udid, required bundleId}) async {
          events.add('terminate:$udid:$bundleId');
        },
        launch:
            ({
              required udid,
              required bundleId,
              required profile,
              onRestartRequested,
            }) async {
              events.add('launch:$udid:$bundleId:${profile.arguments.single}');
            },
      );

      await operation.run(
        pack: const PackResult(
          outputPath: '/build/App.app',
          bundleId: 'com.example.app',
        ),
        selector: null,
        mode: DeviceSearchMode.all,
        launchProfile: const CoreDeviceLaunchProfile.native(arguments: ['arg']),
      );

      expect(events, [
        'resolve',
        'install:/build/App.app:U1:com.example.app',
        'terminate:U1:XCR-TEST.com.example.app',
        // Launched with the id install() returned, not the requested one.
        'launch:U1:XCR-TEST.com.example.app:arg',
      ]);
    },
  );

  test('run rejects iOS 16 before terminate or install', () async {
    final events = <String>[];
    final operation = DeviceRunOperation(
      log: testLog(),
      backend: FakeDeviceBackend(
        device: const Device(
          name: 'Phone',
          udid: 'U1',
          type: ConnectionType.usb,
        ),
        events: events,
      ),
      osMajorVersion: (_) async => 16,
      terminate: ({required udid, required bundleId}) async {
        events.add('terminate');
      },
      launch:
          ({
            required udid,
            required bundleId,
            required profile,
            onRestartRequested,
          }) async {
            events.add('launch');
          },
    );

    await expectLater(
      operation.run(
        pack: const PackResult(
          outputPath: '/build/App.app',
          bundleId: 'com.example.app',
        ),
        selector: null,
        mode: DeviceSearchMode.all,
        launchProfile: const CoreDeviceLaunchProfile.native(),
      ),
      throwsA(isA<XcrossError>()),
    );
    expect(events, ['resolve']);
  });

  test('install flow opts into iOS 16 DDI launch after installation', () async {
    final events = <String>[];
    const device = Device(name: 'Phone', udid: 'U16', type: ConnectionType.usb);
    final operation = DeviceRunOperation(
      log: testLog(),
      backend: FakeDeviceBackend(device: device, events: events),
      osMajorVersion: (_) async => 16,
      terminate: ({required udid, required bundleId}) async {
        events.add('terminate');
      },
      launch:
          ({
            required udid,
            required bundleId,
            required profile,
            onRestartRequested,
          }) async {
            events.add('coredevice launch');
          },
    );

    await operation.run(
      pack: const PackResult(outputPath: '/build/App.app', bundleId: 'com.app'),
      selector: 'U16',
      mode: DeviceSearchMode.usb,
      launchProfile: const CoreDeviceLaunchProfile.native(),
      legacyLauncher: LegacyDeviceLauncher(
        log: testLog(),
        run: (args, {timeout}) async {
          events.add(args.first);
          return const CapturedProcess(0, '', '');
        },
      ),
    );

    expect(events, ['resolve', 'install:/build/App.app:U16:com.app']);
  });

  test('run rejects framework output before device discovery', () async {
    final events = <String>[];
    final operation = DeviceRunOperation(
      log: testLog(),
      backend: FakeDeviceBackend(
        device: const Device(
          name: 'Phone',
          udid: 'U1',
          type: ConnectionType.usb,
        ),
        events: events,
      ),
      osMajorVersion: (_) async => 17,
      terminate: ({required udid, required bundleId}) async {
        events.add('terminate');
      },
      launch:
          ({
            required udid,
            required bundleId,
            required profile,
            onRestartRequested,
          }) async {
            events.add('launch');
          },
    );

    await expectLater(
      operation.run(
        pack: const PackResult(
          outputPath: '/build/App.framework',
          bundleId: 'com.example.app',
          kind: PackOutputKind.framework,
        ),
        selector: null,
        mode: DeviceSearchMode.all,
        launchProfile: const CoreDeviceLaunchProfile.native(),
      ),
      throwsA(isA<XcrossError>()),
    );
    expect(events, isEmpty);
  });
}

@internal
final class FakeDeviceBackend implements DeviceBackend {
  FakeDeviceBackend({required this.device, required this.events});

  final Device device;
  final List<String> events;

  @override
  Future<Device> resolveDevice({
    required DeviceSearchMode mode,
    String? selector,
  }) async {
    events.add('resolve');
    return device;
  }

  @override
  Future<String> install(
    String appOrIpaPath, {
    required Device device,
    required String bundleId,
    String? projectRoot,
  }) async {
    events.add('install:$appOrIpaPath:${device.udid}:$bundleId');
    return 'XCR-TEST.$bundleId';
  }

  @override
  Future<String> sign(
    String appPath, {
    required Device device,
    required String bundleId,
    String? projectRoot,
  }) async {
    events.add('sign:$appPath:${device.udid}:$bundleId');
    return 'XCR-TEST.$bundleId';
  }

  @override
  Future<String> signForDevices(
    String appPath, {
    required List<String> deviceUdids,
    required String bundleId,
    String? projectRoot,
  }) async {
    events.add('signForDevices:$appPath:${deviceUdids.join(',')}:$bundleId');
    return 'XCR-TEST.$bundleId';
  }
}
