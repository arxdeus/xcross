// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:dart_mobile_device/host/shared/posix_device_host.dart';

final class MacOSDeviceHost extends PosixDeviceHost {
  const MacOSDeviceHost(super.runner);

  @override
  String describeDeviceServiceUnavailable(String address) =>
      'usbmuxd is not reachable at $address. Check that the macOS usbmuxd '
      'service is running (or unset USBMUXD_SOCKET_ADDRESS if overridden) '
      'and reconnect the iPhone, then retry.';
}
