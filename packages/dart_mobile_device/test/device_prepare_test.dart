// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/host/macos/macos_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/host/windows/windows_privileges.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:dart_mobile_device/host/linux/linux_device_host.dart';
import 'package:dart_mobile_device/host/macos/macos_device_host.dart';
import 'package:dart_mobile_device/host/windows/windows_device_host.dart';
import 'package:dart_mobile_device/shared/errors/errors.dart';
import 'package:dart_mobile_device/src/shared/preparation/tunnel_failure_guidance.dart';
import 'package:dart_mobile_device/src/target/iphone/preparation/developer_disk_image.dart';
import 'package:dart_mobile_device/src/target/iphone/preparation/wireless_device_preparation.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';

import 'test_log_output.dart';
import 'wireless_device_preparation_test.dart';

void main() {
  test('selected host policies own preparation and service guidance', () {
    final runner = ProcessRunner(
      MacOSHost(),
      log: testLog(),
      stdinStream: const Stream.empty(),
      stdoutSink: testSink(),
      stderrSink: testSink(),
    );
    final linux = LinuxDeviceHost(runner);
    final macos = MacOSDeviceHost(runner);
    final windows = WindowsDeviceHost(runner);
    const failure = ['Failed to connect to usbmuxd socket.'];
    expect(
      linux.describeTunnelFailure(failure),
      contains('sudo systemctl start usbmuxd'),
    );
    expect(macos.describeTunnelFailure(failure), isNot(contains('systemctl')));
    expect(
      windows.describeTunnelFailure(failure),
      isNot(contains('systemctl')),
    );
    expect(windows.preparationDeniedMessage, contains('PowerShell'));
    expect(linux.preparationDeniedMessage, isNot(contains('Windows')));
    expect(macos.preparationDeniedMessage, isNot(contains('Windows')));
    for (final policy in [linux, macos, windows]) {
      final disconnected = policy.describeTunnelFailure([
        'Device is not connected',
      ]);
      expect(disconnected, contains('replug'));
      expect(disconnected, isNot(contains('systemctl')));
    }
  });

  group('USB disk image mount', () {
    late MountProcesses processes;
    late DeveloperDiskImage image;

    setUp(() {
      processes = MountProcesses();
      final runner = ProcessRunner(
        WindowsHost(processes: processes),
        configuration: ProcessConfiguration(
          normalizedTools: const {'pymobiledevice3': r'C:\fixture\pymd.exe'},
          effectiveChildEnvironment: const {},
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
      image = DeveloperDiskImage(
        pymd,
        describeFailure: pymd.hostPolicy.describeTunnelFailure,
      );
    });

    Future<void> expectMountFailure(Matcher message) => expectLater(
      image.mountUsb(),
      throwsA(isA<TunnelError>().having((e) => e.message, 'message', message)),
    );

    test('explicit false replaces cable advice on exit-zero failure', () async {
      await expectMountFailure(
        allOf(
          contains('Settings > Privacy & Security > Developer Mode'),
          isNot(contains('Device is not connected')),
          isNot(contains('replug')),
        ),
      );
      expect(processes.commands, [
        'mounter auto-mount',
        'amfi developer-mode-status',
      ]);
    });

    for (final (output, exitCode) in [
      ('true', 0),
      ('', 0),
      ('not false', 0),
      ('false', 1),
    ]) {
      test(
        'keeps disconnect guidance for status "$output" (exit $exitCode)',
        () async {
          processes.status = utf8.encode(output);
          processes.statusExit = exitCode;
          await expectMountFailure(
            allOf(
              contains('Device is not connected'),
              contains('replug'),
              isNot(contains('Developer Mode')),
            ),
          );
        },
      );
    }

    test('invalid UTF-8 in the probe keeps disconnect guidance', () async {
      processes.status = const [0xff];
      await expectMountFailure(contains('replug'));
    });

    test('successful mount skips the status check', () async {
      processes.mountError = '';
      await image.mountUsb();
      expect(processes.commands, ['mounter auto-mount']);
    });

    test('unreachable usbmuxd skips the status check', () async {
      processes.mountError = 'Failed to connect to usbmuxd socket';
      await expectMountFailure(contains('usbmuxd is not reachable'));
      expect(processes.commands, ['mounter auto-mount']);
    });
  });

  group('DevicePrepare wireless bootstrap', () {
    test('USB lockdown wins even when saved pairings exist', () {
      expect(
        WirelessDevicePreparation.wirelessBootstrapSequence(
          hasUsbDevice: true,
          hasSavedPairings: true,
        ),
        [WirelessBootstrapPath.usbLockdown],
      );
    });

    test('tries saved pairing then falls back to pair-host without USB', () {
      expect(
        WirelessDevicePreparation.wirelessBootstrapSequence(
          hasUsbDevice: false,
          hasSavedPairings: true,
        ),
        [WirelessBootstrapPath.savedPairing, WirelessBootstrapPath.pairHost],
      );
    });

    test('pair-host is only used without USB or saved pairings', () {
      expect(
        WirelessDevicePreparation.wirelessBootstrapSequence(
          hasUsbDevice: false,
          hasSavedPairings: false,
        ),
        [WirelessBootstrapPath.pairHost],
      );
    });

    test('USB bootstrap uses remote pairing over existing lockdown trust', () {
      const udid = '00008030-TEST';
      expect(WirelessDevicePreparation.lockdownRemotePairArgs(udid), [
        'lockdown',
        'remotepairing',
        '--pair',
        '--udid',
        udid,
      ]);
      expect(WirelessDevicePreparation.lockdownWifiArgs(udid), [
        'lockdown',
        'wifi-connections',
        'on',
        '--udid',
        udid,
      ]);
    });
  });

  group('describeDeviceTunnelFailure', () {
    // `lockdown start-tunnel` exits 0 on these failures, so the captured
    // stderr is the only signal about what actually went wrong.
    test('explains a disconnected device', () {
      final message = describeDeviceTunnelFailure([
        'ERROR Device is not connected',
      ]);
      expect(message, contains('Device is not connected'));
      expect(message, contains('replug'));
    });

    test('explains an unreachable usbmuxd', () {
      final message = describeDeviceTunnelFailure([
        'ERROR Failed to connect to usbmuxd socket.',
      ]);
      expect(message, contains('Restore the host device connection service'));
      expect(message, isNot(contains('systemctl')));
    });

    test('passes through unknown output without a hint', () {
      final message = describeDeviceTunnelFailure(['something odd']);
      expect(message.trim(), 'something odd');
    });

    test('is empty when the process said nothing', () {
      expect(describeDeviceTunnelFailure([]), isEmpty);
    });
  });
}

@internal
final class MountProcesses implements HostProcessInterface {
  final commands = <String>[];
  String mountError = 'ERROR Device is not connected';
  List<int> status = utf8.encode('false\r\n');
  int statusExit = 0;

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
    final command = arguments.join(' ');
    commands.add(command);
    return switch (command) {
      'mounter auto-mount' => WirelessChild(
        error: mountError,
      )..exited.complete(0),
      'amfi developer-mode-status' => WirelessChild.bytes(
        status,
      )..exited.complete(statusExit),
      _ => throw StateError('unexpected command: $command'),
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
