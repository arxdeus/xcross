// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

/// Parsed usbmuxd endpoint: TCP (`host:port`) or a Unix domain socket path.
sealed class UsbmuxEndpoint {
  const UsbmuxEndpoint();
}

/// A TCP usbmuxd endpoint.
final class UsbmuxTcpEndpoint extends UsbmuxEndpoint {
  const UsbmuxTcpEndpoint(this.host, this.port);

  final String host;
  final int port;
}

/// A Unix domain socket usbmuxd endpoint.
final class UsbmuxUnixEndpoint extends UsbmuxEndpoint {
  const UsbmuxUnixEndpoint(this.path);

  final String path;
}

final _bracketedHostPort = RegExp(r'^\[([^\[\]/]+)\]:(\d+)$');
final _plainHostPort = RegExp(r'^([^\[\]/:]+):(\d+)$');

/// Parses [address] in `USBMUXD_SOCKET_ADDRESS` form (`host:port`,
/// `[ipv6]:port`, or a Unix socket path optionally prefixed with `unix:`).
///
/// Throws [FormatException] for malformed bracketed addresses, empty paths,
/// or out-of-range TCP ports.
UsbmuxEndpoint parseUsbmuxAddress(String address) {
  final trimmed = address.trim();
  if (trimmed.isEmpty) {
    throw FormatException('Empty usbmux address.', address);
  }
  if (trimmed.startsWith('unix:')) {
    final path = trimmed.substring(5);
    if (path.isEmpty) {
      throw FormatException('Empty unix socket path in "$address".', address);
    }
    return UsbmuxUnixEndpoint(path);
  }
  if (trimmed.startsWith('[') || trimmed.contains(']')) {
    final match = _bracketedHostPort.firstMatch(trimmed);
    if (match == null) {
      throw FormatException(
        'Invalid bracketed usbmux address "$address".',
        address,
      );
    }
    return UsbmuxTcpEndpoint(match[1]!, _parsePort(match[2]!, address));
  }
  final tcp = _plainHostPort.firstMatch(trimmed);
  if (tcp != null) {
    return UsbmuxTcpEndpoint(tcp[1]!, _parsePort(tcp[2]!, address));
  }
  return UsbmuxUnixEndpoint(trimmed);
}

int _parsePort(String raw, String address) {
  final port = int.tryParse(raw);
  if (port == null || port < 1 || port > 65535) {
    throw FormatException(
      'Invalid usbmux TCP port "$raw" in "$address" (must be 1..65535).',
      address,
    );
  }
  return port;
}

/// Connects to usbmuxd at [address] in `USBMUXD_SOCKET_ADDRESS` form.
Future<Socket> connectUsbmux(
  String address, {
  Duration timeout = const Duration(seconds: 2),
}) => Future.sync(
  () => switch (parseUsbmuxAddress(address)) {
    UsbmuxTcpEndpoint(:final host, :final port) => Socket.connect(
      host,
      port,
      timeout: timeout,
    ),
    UsbmuxUnixEndpoint(:final path) => Socket.connect(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
      timeout: timeout,
    ),
  },
);

/// Whether the usbmux service accepts a connection at [address].
///
/// [address] is TCP (`host:port`) or a Unix socket path. Never throws.
Future<bool> usbmuxServiceReachable(
  String address, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  try {
    final socket = await connectUsbmux(address, timeout: timeout);
    socket.destroy();
    return true;
  } on Object {
    return false;
  }
}
