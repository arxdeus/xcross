// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/process/process.dart';
import 'package:dart_mobile_device/host/shared/usbmux_service_probe.dart';
import 'package:dart_mobile_device/shared/host/device_host_policy.dart';
import 'package:dart_mobile_device/src/shared/preparation/tunnel_failure_guidance.dart';

abstract base class PosixDeviceHost implements DeviceHostPolicy {
  const PosixDeviceHost(this.runner);
  final ProcessRunner runner;

  @override
  String get defaultDeviceServiceAddress => '/var/run/usbmuxd';

  @override
  String get preparationDeniedMessage =>
      'xcross needs elevated privileges to create the RSD tunnel.\n'
      'Run the displayed preparation steps with an authorized account.';

  @override
  String describeTunnelFailure(List<String> recent) =>
      describeDeviceTunnelFailure(recent);

  @override
  String elevatedCommand(String arguments) => 'sudo pymobiledevice3 $arguments';

  @override
  Future<bool> lockdownTunnelLooksAlive() async {
    try {
      final result = await runner.run(await runner.locateTool('pgrep'), [
        '-f',
        'pymobiledevice3.*lockdown.*start-tunnel',
      ]);
      return result.exitCode == 0 && result.stdout.trim().isNotEmpty;
    } on Object {
      return false;
    }
  }

  static const defaultUsbmuxAddress = '/var/run/usbmuxd';

  @override
  String get defaultDeviceServiceAddress => defaultUsbmuxAddress;

  @override
  Future<String?> deviceServiceProblem(String? usbmuxAddress) async {
    final address = usbmuxAddress ?? defaultUsbmuxAddress;
    final serviceIsReachable = await usbmuxServiceReachable(address);
    if (serviceIsReachable) return null;
    return 'usbmuxd is not reachable at $address. Install usbmuxd and start '
        'it: sudo systemctl start usbmuxd (and add the udev rules shipped '
        'with usbmuxd if the device is not detected).';
  }
}
