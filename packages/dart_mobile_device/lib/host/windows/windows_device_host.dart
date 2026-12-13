// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/process/process.dart';
import 'package:dart_mobile_device/host/shared/usbmux_service_probe.dart';
import 'package:dart_mobile_device/shared/host/device_host_policy.dart';
import 'package:dart_mobile_device/src/shared/preparation/tunnel_failure_guidance.dart';

final class WindowsDeviceHost implements DeviceHostPolicy {
  const WindowsDeviceHost(this.runner);
  final ProcessRunner runner;

  // Redirected Python output otherwise uses the Windows ANSI code page.
  @override
  Map<String, String> get pymdEnvironment => const {
    'PYTHONIOENCODING': 'utf-8',
  };

  @override
  String get preparationDeniedMessage =>
      'xcross needs Administrator rights to create the Windows RSD tunnel.\n'
      'Open PowerShell with "Run as administrator", then run:\n'
      '    xcross tunnel';

  @override
  String describeTunnelFailure(List<String> recent) =>
      describeDeviceTunnelFailure(recent);

  @override
  String elevatedCommand(String arguments) => 'pymobiledevice3 $arguments';

  @override
  Future<bool> lockdownTunnelLooksAlive() async {
    try {
      final result = await runner.run(
        await runner.locateTool('powershell'),
        const [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r"Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'lockdown.*start-tunnel|start-tunnel' } | Select-Object -First 1 -ExpandProperty ProcessId",
        ],
      );
      return result.exitCode == 0 && result.stdout.trim().isNotEmpty;
    } on Object {
      return false;
    }
  }

  static const defaultUsbmuxAddress = '127.0.0.1:27015';

  @override
  String get defaultDeviceServiceAddress => defaultUsbmuxAddress;

  @override
  Future<String?> deviceServiceProblem(String? usbmuxAddress) async {
    final address = usbmuxAddress ?? defaultUsbmuxAddress;
    final serviceIsReachable = await usbmuxServiceReachable(address);
    if (serviceIsReachable) return null;
    return 'Apple Mobile Device Service is not reachable at $address. '
        'Install Apple Devices or iTunes and make sure "Apple Mobile Device '
        'Service" is running (Administrator PowerShell: Start-Service '
        '"Apple Mobile Device Service").';
  }
}
