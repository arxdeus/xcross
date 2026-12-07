// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/shared/diagnostics/device_probe.dart';
import 'package:dart_mobile_device/target/iphone/device/os_version.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd_devices.dart';

final class PymdDeviceDiagnostics implements DeviceDiagnostics {
  PymdDeviceDiagnostics(this.pymd);

  final Pymd pymd;
  late final PymdDevices _devices = PymdDevices(pymd);
  late final OsVersion _osVersion = OsVersion(pymd);

  @override
  Future<String> resolveExecutable() async => (await pymd.resolve()).executable;

  @override
  Future<List<Device>> devices() => _devices.devices();

  @override
  Future<int?> osMajorVersion(Device device) => _osVersion.deviceOSMajorVersion(
    device.udid,
    overTunnel: device.source == DeviceSource.tunneld,
  );
}
