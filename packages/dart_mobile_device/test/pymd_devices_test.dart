// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/host/windows/windows_privileges.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:dart_mobile_device/host/windows/windows_device_host.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/shared/errors/errors.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd_devices.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';

import 'test_log_output.dart';
import 'wireless_device_preparation_test.dart';

void main() {
  for (final bounded in [true, false]) {
    test('Windows usbmux preserves U+2019 (bounded: $bounded)', () async {
      const env = {
        'Path': r'C:\fixture',
        'pythonioencoding': 'cp1254',
        'USBMUXD_SOCKET_ADDRESS': 'fixture-usbmux',
      };
      final runner = ProcessRunner(
        WindowsHost(environment: env, processes: WindowsUsbmuxProcesses()),
        configuration: ProcessConfiguration(
          normalizedTools: const {'pymobiledevice3': r'C:\fixture\pymd.exe'},
          effectiveChildEnvironment: env,
        ),
        log: testLog(),
        stdinStream: const Stream.empty(),
        stdoutSink: testSink(),
        stderrSink: testSink(),
      );
      final pymd = Pymd(
        runner,
        hostPolicy: WindowsDeviceHost(runner),
        privileges: WindowsPrivileges(runner),
        console: TestDeviceConsole(),
        localHttp: testLocalHttp(),
      );

      final devices = bounded
          ? await PymdDevices(pymd).devices(mode: DeviceSearchMode.usb)
          : PymdDevices.parseDevices(
              (await pymd.run(['usbmux', 'list', '--usb'])).stdout,
            );
      expect(devices.single.name, 'Ada\u2019s iPhone');
      expect(runner.effectiveEnvironment, env);
    });
  }

  group('PymdDevices.parseDevices', () {
    // Captured verbatim from a real `pymobiledevice3 usbmux list` run
    // (10.3.0) against a connected USB iPhone.
    const usbSample = '''
[
    {
        "BuildVersion": "23D8133",
        "ConnectionType": "USB",
        "DeviceClass": "iPhone",
        "DeviceName": "iPhone Mind",
        "Identifier": "00008030-000664292232802E",
        "ProductType": "iPhone12,1",
        "ProductVersion": "26.3.1",
        "UniqueDeviceID": "00008030-000664292232802E"
    }
]''';

    test('parses name, udid, and USB connection type', () {
      final devices = PymdDevices.parseDevices(usbSample);
      expect(devices, hasLength(1));
      expect(devices.single.name, 'iPhone Mind');
      expect(devices.single.udid, '00008030-000664292232802E');
      expect(devices.single.type, ConnectionType.usb);
      expect(devices.single.osVersion, '26.3.1');
    });

    test('parses a Network connection type as wifi', () {
      const sample = '''
[
    {
        "ConnectionType": "Network",
        "DeviceName": "iPhone Mind",
        "UniqueDeviceID": "00008030-000664292232802E"
    }
]''';
      final devices = PymdDevices.parseDevices(sample);
      expect(devices.single.type, ConnectionType.wifi);
    });

    test('returns an empty list for an empty array', () {
      expect(PymdDevices.parseDevices('[]'), isEmpty);
    });

    test('parses multiple devices', () {
      const sample = '''
[
    {"ConnectionType": "USB", "DeviceName": "A", "UniqueDeviceID": "AAA"},
    {"ConnectionType": "Network", "DeviceName": "B", "UniqueDeviceID": "BBB"}
]''';
      final devices = PymdDevices.parseDevices(sample);
      expect(devices, hasLength(2));
      expect(devices[0].name, 'A');
      expect(devices[1].type, ConnectionType.wifi);
    });

    test('explains that usbmuxd is down when output is empty', () {
      // `usbmux list` exits 0 and prints nothing when usbmuxd is not
      // running, which used to surface as a raw FormatException trace.
      expect(
        () => PymdDevices.parseDevices('   \n'),
        throwsA(
          isA<TunnelError>().having(
            (e) => e.toString(),
            'message',
            contains('usbmuxd'),
          ),
        ),
      );
    });

    test('throws TunnelError for non-JSON output', () {
      expect(
        () => PymdDevices.parseDevices('Traceback (most recent call last):'),
        throwsA(isA<TunnelError>()),
      );
    });

    test('throws TunnelError when the top-level JSON is not an array', () {
      expect(() => PymdDevices.parseDevices('{}'), throwsA(isA<TunnelError>()));
    });

    test(
      'allowEmptyOutput returns an empty list instead of the usbmuxd error',
      () {
        expect(
          PymdDevices.parseDevices('   \n', allowEmptyOutput: true),
          isEmpty,
        );
      },
    );
  });

  group('PymdDevices.normalizeUdid', () {
    test('strips dashes so usbmuxd and tunneld spellings compare equal', () {
      expect(
        PymdDevices.normalizeUdid('00008030-000664292232802E'),
        PymdDevices.normalizeUdid('00008030000664292232802E'),
      );
    });
  });
}

@internal
final class WindowsUsbmuxProcesses implements HostProcessInterface {
  @override
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    ProcessStartMode mode = ProcessStartMode.normal,
  }) async {
    expect(executable, r'C:\fixture\pymd.exe');
    expect(arguments, ['usbmux', 'list', '--usb']);
    expect(environment, {
      'Path': r'C:\fixture',
      'PYTHONIOENCODING': 'utf-8',
      'USBMUXD_SOCKET_ADDRESS': 'fixture-usbmux',
    });
    return WirelessChild(
      body:
          '[{"ConnectionType":"USB","DeviceName":"Ada\u2019s iPhone", '
          '"UniqueDeviceID":"USB"}]',
    )..exited.complete(0);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
