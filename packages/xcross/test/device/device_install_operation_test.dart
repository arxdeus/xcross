// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:args/command_runner.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/target/iphone/device/ddi_locator.dart';
import 'package:xcross/src/target/iphone/device/device_backend.dart';
import 'package:xcross/src/target/iphone/device/device_install_operation.dart';
import 'package:xcross/src/target/iphone/device/device_run_operation.dart';
import 'package:xcross/src/target/iphone/device/legacy_device_launcher.dart';

import '../cli/runtime_fixture.dart';
import 'test_log_output.dart';

void main() {
  group('DeviceInstallOperation', () {
    test(
      'resign + launch installs, invokes onInstalled before launch, and launches detached with signed bundle id',
      () async {
        final events = <String>[];
        final logOutput = TestLogOutput();
        final log = Log(output: logOutput);
        const device = Device(
          name: 'Phone',
          udid: 'U17',
          type: ConnectionType.wifi,
          source: DeviceSource.tunneld,
          osVersion: '17.4',
        );
        final installer = _installer(device: device, events: events, log: log);

        await installer.install(
          appPath: '/tmp/work/Runner.app',
          bundleId: 'com.example.app',
          selector: 'Phone',
          mode: DeviceSearchMode.wifi,
          ddiDirectory: null,
          launch: true,
          resign: true,
          onInstalled: () => events.add('cleanup-work'),
        );

        expect(events, [
          'resolve:wifi:Phone',
          'backend.install:/tmp/work/Runner.app:U17:com.example.app',
          'cleanup-work',
          'launchDetached:U17:XCR-TEAM.com.example.app',
        ]);
      },
    );

    test(
      'resign + no-launch logs the actual team-qualified bundle id returned by backend.install',
      () async {
        final events = <String>[];
        final logOutput = TestLogOutput();
        final log = Log(output: logOutput);
        const device = Device(
          name: 'Phone',
          udid: 'U17',
          type: ConnectionType.usb,
          osVersion: '17.4',
        );
        final installer = _installer(device: device, events: events, log: log);

        await installer.install(
          appPath: '/tmp/work/Runner.app',
          bundleId: 'com.example.app',
          selector: null,
          mode: DeviceSearchMode.all,
          ddiDirectory: null,
          launch: false,
          resign: true,
          onInstalled: () => events.add('cleanup-work'),
        );

        expect(events, [
          'resolve:all:null',
          'backend.install:/tmp/work/Runner.app:U17:com.example.app',
          'cleanup-work',
        ]);
        expect(
          logOutput.messages.join('\n'),
          contains('XCR-TEAM.com.example.app'),
        );
      },
    );

    test(
      'no-resign + launch installs signed bundle directly, cleans up work, and launches detached',
      () async {
        final events = <String>[];
        final logOutput = TestLogOutput();
        final log = Log(output: logOutput);
        const device = Device(
          name: 'Phone',
          udid: 'U17',
          type: ConnectionType.wifi,
          source: DeviceSource.tunneld,
          osVersion: '18.1',
        );
        final installer = _installer(device: device, events: events, log: log);

        await installer.install(
          appPath: '/tmp/work/Runner.app',
          bundleId: 'com.example.signed',
          selector: 'U17',
          mode: DeviceSearchMode.all,
          ddiDirectory: null,
          launch: true,
          resign: false,
          onInstalled: () => events.add('cleanup-work'),
        );

        expect(events, [
          'resolve:all:U17',
          'installSigned:/tmp/work/Runner.app:U17:tunnel=true',
          'cleanup-work',
          'launchDetached:U17:com.example.signed',
        ]);
      },
    );

    test(
      'no-resign + no-launch installs signed bundle and logs original bundle id',
      () async {
        final events = <String>[];
        final logOutput = TestLogOutput();
        final log = Log(output: logOutput);
        const device = Device(
          name: 'Phone',
          udid: 'U16',
          type: ConnectionType.usb,
          osVersion: '16.7',
        );
        final installer = _installer(device: device, events: events, log: log);

        await installer.install(
          appPath: '/tmp/work/Runner.app',
          bundleId: 'com.example.signed',
          selector: null,
          mode: DeviceSearchMode.usb,
          ddiDirectory: null,
          launch: false,
          resign: false,
          onInstalled: () => events.add('cleanup-work'),
        );

        expect(events, [
          'resolve:usb:null',
          'installSigned:/tmp/work/Runner.app:U16:tunnel=false',
          'cleanup-work',
        ]);
        expect(logOutput.messages.join('\n'), contains('com.example.signed'));
      },
    );

    test(
      'launch on iOS < 15 rejects before signing, installing, or cleanup',
      () async {
        final events = <String>[];
        final logOutput = TestLogOutput();
        final log = Log(output: logOutput);
        const device = Device(
          name: 'Old Phone',
          udid: 'U14',
          type: ConnectionType.usb,
          osVersion: '14.8',
        );
        final installer = _installer(device: device, events: events, log: log);

        await expectLater(
          installer.install(
            appPath: '/tmp/work/Runner.app',
            bundleId: 'com.example.app',
            selector: 'U14',
            mode: DeviceSearchMode.usb,
            ddiDirectory: null,
            launch: true,
            resign: true,
            onInstalled: () => events.add('cleanup-work'),
          ),
          throwsA(
            isA<XcrossError>().having(
              (error) => error.message,
              'message',
              'xcross requires iOS 15 or later.',
            ),
          ),
        );

        expect(events, ['resolve:usb:U14']);
      },
    );
  });

  group('XcrossCli install wiring', () {
    test('registers install command with generated standard device flags', () {
      final runner = XcrossCli.buildRunner(
        testApplication(),
        configTerminal: TestTerminal(),
      );
      final command = runner.commands['install'];
      expect(command, isNotNull);
      expect(
        command!.argParser.options.keys,
        containsAll([
          'device-id',
          'udid',
          'usb',
          'wifi',
          'device-connection',
          'ddi',
          'launch',
          'resign',
          'verbose',
        ]),
      );
      expect(command.argParser.options['device-id']?.abbr, 'd');
      expect(command.argParser.options['udid']?.abbr, 'u');
      expect(() => runner.run(['install']), throwsA(isA<UsageException>()));
    });
  });
}

DeviceInstallOperation _installer({
  required Device device,
  required List<String> events,
  required Log log,
}) {
  final operation = DeviceRunOperation(
    log: log,
    backend: RecordingDeviceBackend(device: device, events: events),
    osVersion: (d) async => d.osVersion,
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
          events.add('debug-launch:$udid:$bundleId');
        },
    launchDetached: ({required udid, required bundleId}) async {
      events.add('launchDetached:$udid:$bundleId');
    },
  );
  return DeviceInstallOperation(
    log: log,
    resolveOperation: () async => operation,
    installSigned: (appPath, {required udid, required overTunnel}) async {
      events.add('installSigned:$appPath:$udid:tunnel=$overTunnel');
    },
    legacyLauncher: LegacyDeviceLauncher(
      log: log,
      run: (args, {timeout}) async {
        events.add('legacy:${args.join(' ')}');
        return const CapturedProcess(0, '', '');
      },
    ),
    ddiLocator: DdiLocator(host: LinuxHost()),
  );
}

@internal
final class RecordingDeviceBackend implements DeviceBackend {
  RecordingDeviceBackend({required this.device, required this.events});

  final Device device;
  final List<String> events;

  @override
  Future<Device> resolveDevice({
    required DeviceSearchMode mode,
    String? selector,
  }) async {
    events.add('resolve:${mode.name}:$selector');
    return device;
  }

  @override
  Future<String> install(
    String appOrIpaPath, {
    required Device device,
    required String bundleId,
    String? projectRoot,
  }) async {
    events.add('backend.install:$appOrIpaPath:${device.udid}:$bundleId');
    return 'XCR-TEAM.$bundleId';
  }

  @override
  Future<String> sign(
    String appPath, {
    required Device device,
    required String bundleId,
    String? projectRoot,
  }) async {
    events.add('backend.sign:$appPath:${device.udid}:$bundleId');
    return 'XCR-TEAM.$bundleId';
  }

  @override
  Future<String> signForDevices(
    String appPath, {
    required List<String> deviceUdids,
    required String bundleId,
    String? projectRoot,
  }) async => 'XCR-TEAM.$bundleId';
}
