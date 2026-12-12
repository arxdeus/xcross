// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

abstract interface class DeviceHostPolicy {
  /// Python stdio overrides for pymobiledevice3 child processes.
  Map<String, String> get pymdEnvironment;

  /// Default usbmux service address used by the host.
  String get defaultDeviceServiceAddress;
  String get preparationDeniedMessage;
  String describeTunnelFailure(List<String> recent);
  String elevatedCommand(String arguments);
  Future<bool> lockdownTunnelLooksAlive();

  /// Returns a user-facing explanation when the local USB device service is
  /// unreachable, or null when it accepts connections.
  Future<String?> deviceServiceProblem(String? usbmuxAddress);
}
