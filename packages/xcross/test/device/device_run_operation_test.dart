// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/target/iphone/device/core_device_launch_profile.dart';
import 'package:xcross/src/target/iphone/device/ddi_locator.dart';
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
        osVersion: (_) async => '17.4',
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
      osVersion: (_) async => '16.7',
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
      throwsA(
        isA<XcrossError>().having(
          (e) => e.message,
          'message',
          contains('[device.ios_unsupported]'),
        ),
      ),
    );
    expect(events, ['resolve']);
  });

  test(
    'install flow opts into iOS 16 DDI launch with full minor osVersion',
    () async {
      final temp = Directory.systemTemp.createTempSync('xcross-run-ddi-');
      addTearDown(() => temp.deleteSync(recursive: true));
      for (final version in ['16.4', '16.10']) {
        final dir = Directory(p.join(temp.path, version))
          ..createSync(recursive: true);
        File(p.join(dir.path, DdiLocator.imageName)).writeAsStringSync('dmg');
        File(
          p.join(dir.path, '${DdiLocator.imageName}.signature'),
        ).writeAsStringSync('sig');
      }

      final events = <String>[];
      final ddiCommands = <List<String>>[];
      const device = Device(
        name: 'Phone',
        udid: 'U16',
        type: ConnectionType.usb,
        osVersion: '16.4',
      );
      final operation = DeviceRunOperation(
        log: testLog(),
        backend: FakeDeviceBackend(device: device, events: events),
        osVersion: (d) async => d.osVersion,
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
        pack: const PackResult(
          outputPath: '/build/App.app',
          bundleId: 'com.app',
        ),
        selector: 'U16',
        mode: DeviceSearchMode.usb,
        launchProfile: const CoreDeviceLaunchProfile.native(),
        ddiLocator: DdiLocator(host: _nativeDdiHost()),
        ddiDirectory: temp.path,
        legacyLauncher: LegacyDeviceLauncher(
          log: testLog(),
          run: (args, {timeout}) async {
            ddiCommands.add(args);
            return const CapturedProcess(0, '', '');
          },
        ),
      );

      expect(events, ['resolve', 'install:/build/App.app:U16:com.app']);
      expect(ddiCommands, [
        [
          'mounter',
          'mount-developer',
          p.join(temp.path, '16.4', DdiLocator.imageName),
          p.join(temp.path, '16.4', '${DdiLocator.imageName}.signature'),
          '--udid',
          'U16',
        ],
        [
          'developer',
          'dvt',
          'launch',
          '--udid',
          'U16',
          '--',
          'XCR-TEST.com.app',
        ],
      ]);
    },
  );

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
      osVersion: (_) async => '17.0',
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

  group('launchInstalled', () {
    test(
      'launches detached on iOS 17+ without attaching debugger or terminating',
      () async {
        final events = <String>[];
        const device = Device(
          name: 'Phone',
          udid: 'U17',
          type: ConnectionType.usb,
          osVersion: '17.5',
        );
        final operation = DeviceRunOperation(
          log: testLog(),
          backend: FakeDeviceBackend(device: device, events: events),
          osVersion: (d) async => d.osVersion,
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
                events.add('debug-launch');
              },
          launchDetached: ({required udid, required bundleId}) async {
            events.add('detached:$udid:$bundleId');
          },
        );

        await operation.launchInstalled(
          device: device,
          bundleId: 'com.example.app',
        );

        expect(events, ['detached:U17:com.example.app']);
      },
    );

    test(
      'uses full minor version for iOS 15/16 DDI lookup and legacy launch',
      () async {
        final temp = Directory.systemTemp.createTempSync('xcross-launch-ddi-');
        addTearDown(() => temp.deleteSync(recursive: true));
        for (final version in ['16.4', '16.10']) {
          final dir = Directory(p.join(temp.path, version))
            ..createSync(recursive: true);
          File(p.join(dir.path, DdiLocator.imageName)).writeAsStringSync('dmg');
          File(
            p.join(dir.path, '${DdiLocator.imageName}.signature'),
          ).writeAsStringSync('sig');
        }

        final commands = <List<String>>[];
        const device = Device(
          name: 'Phone',
          udid: 'U16',
          type: ConnectionType.usb,
          osVersion: '16.4',
        );
        final operation = DeviceRunOperation(
          log: testLog(),
          backend: FakeDeviceBackend(device: device, events: []),
          osVersion: (_) async => null,
          terminate: ({required udid, required bundleId}) async {},
          launch:
              ({
                required udid,
                required bundleId,
                required profile,
                onRestartRequested,
              }) async {},
          launchDetached: ({required udid, required bundleId}) {
            fail('should not use detached CoreDevice launch on iOS 16');
          },
        );

        await operation.launchInstalled(
          device: device,
          bundleId: 'com.example.app',
          ddiLocator: DdiLocator(host: _nativeDdiHost()),
          ddiDirectory: temp.path,
          legacyLauncher: LegacyDeviceLauncher(
            log: testLog(),
            run: (args, {timeout}) async {
              commands.add(args);
              return const CapturedProcess(0, '', '');
            },
          ),
        );

        expect(
          commands.first[2],
          p.join(temp.path, '16.4', 'DeveloperDiskImage.dmg'),
        );
        expect(commands.last, [
          'developer',
          'dvt',
          'launch',
          '--udid',
          'U16',
          '--',
          'com.example.app',
        ]);
      },
    );

    test('rejects iOS < 15 and iOS 16 without legacyLauncher', () async {
      const ios14 = Device(
        name: 'Old',
        udid: 'U14',
        type: ConnectionType.usb,
        osVersion: '14.8',
      );
      const ios16 = Device(
        name: 'Legacy',
        udid: 'U16',
        type: ConnectionType.usb,
        osVersion: '16.7',
      );
      final operation = DeviceRunOperation(
        log: testLog(),
        backend: FakeDeviceBackend(device: ios14, events: []),
        osVersion: (d) async => d.osVersion,
        terminate: ({required udid, required bundleId}) async {},
        launch:
            ({
              required udid,
              required bundleId,
              required profile,
              onRestartRequested,
            }) async {},
        launchDetached: ({required udid, required bundleId}) async {},
      );

      await expectLater(
        operation.launchInstalled(device: ios14, bundleId: 'com.example.app'),
        throwsA(isA<XcrossError>()),
      );
      await expectLater(
        operation.launchInstalled(device: ios16, bundleId: 'com.example.app'),
        throwsA(isA<XcrossError>()),
      );
    });
  });
}

PlatformHostInterface _nativeDdiHost() =>
    Platform.isWindows ? WindowsHost() : LinuxHost();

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
