// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

abstract interface class DeviceHostPolicy {
  /// Default usbmux service address used by the host.
  String get defaultDeviceServiceAddress;
  String get preparationDeniedMessage;
  String describeTunnelFailure(List<String> recent);
  String elevatedCommand(String arguments);
  Future<bool> lockdownTunnelLooksAlive();
}
