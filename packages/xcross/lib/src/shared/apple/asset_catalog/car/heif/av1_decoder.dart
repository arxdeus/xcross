// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/yuv_image.dart';

// CONTRACT stub: the AV1 lane implements it.

/// Pure-Dart decoder for the AV1 intra frames AVIF stores (Main, High and
/// Professional profiles where feasible, 8/10/12-bit).
@internal
abstract final class Av1Decoder {
  /// Decodes one frame. [configObus] are the `configOBUs` of the `av1C`
  /// box (may be empty, usually a sequence header); [sample] is the item
  /// data: a low-overhead bitstream of OBUs (sequence header, frame).
  /// Throws a [FormatException] describing the problem without a file name.
  static YuvImage decode(Uint8List configObus, Uint8List sample) =>
      throw UnimplementedError();
}
