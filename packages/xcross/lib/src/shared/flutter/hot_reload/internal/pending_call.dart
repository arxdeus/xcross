// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';

import 'package:meta/meta.dart';

/// An in-flight JSON-RPC call and the timer that bounds it.
@internal
@immutable
final class PendingCall {
  const PendingCall({required this.completer, required this.timeout});

  final Completer<Map<String, dynamic>> completer;
  final Timer timeout;
}
