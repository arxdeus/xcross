// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

/// A plist dictionary entry staged for DER encoding, keyed by its UTF-8
/// encoded name so entries can be sorted bytewise.
@internal
@immutable
final class PlistDerEntry {
  const PlistDerEntry({required this.key, required this.value});

  final Uint8List key;
  final Object? value;
}
