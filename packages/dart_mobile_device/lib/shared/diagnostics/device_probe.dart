// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:dart_mobile_device/shared/device/models/device.dart';

abstract interface class DeviceDiagnostics {
  Future<String> resolveExecutable();
  Future<List<Device>> devices();
  Future<int?> osMajorVersion(Device device);
}
