// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

abstract interface class DeviceSockets {
  Future<Socket> connect(String host, int port, {Duration? timeout});

  Future<ServerSocket> bindLoopback({int port = 0});
}
