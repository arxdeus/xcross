// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

/// Whether the usbmux service accepts a connection at [address].
///
/// [address] is TCP (`host:port`) or a Unix socket path. Never throws.
Future<bool> usbmuxServiceReachable(
  String address, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  try {
    final socket = await _connect(address.trim(), timeout);
    socket.destroy();
    return true;
  } on Object {
    return false;
  }
}

final _hostPort = RegExp(r'^\[?([^\[\]/]+?)\]?:(\d+)$');

Future<Socket> _connect(String address, Duration timeout) {
  final tcp = _hostPort.firstMatch(address);
  if (tcp != null) {
    return Socket.connect(tcp[1], int.parse(tcp[2]!), timeout: timeout);
  }
  final path = address.startsWith('unix:') ? address.substring(5) : address;
  return Socket.connect(
    InternetAddress(path, type: InternetAddressType.unix),
    0,
    timeout: timeout,
  );
}
