// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// RSD tunnel endpoint for a device.
@internal
@immutable
final class Tunnel {
  const Tunnel({required this.address, required this.port});

  /// Tunnel IPv6 (or v4) address of the device.
  final String address;

  /// RSD handshake port.
  final int port;
}
