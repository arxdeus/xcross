// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

/// A decoded PEM block: its `BEGIN`/`END` [label] and the base64-decoded body.
@internal
@immutable
final class PemBlock {
  const PemBlock({required this.label, required this.bytes});

  final String label;
  final Uint8List bytes;
}
