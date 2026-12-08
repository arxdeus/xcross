// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/yuv_image.dart';

// CONTRACT stub: the HEVC lane implements it.

/// Pure-Dart decoder for the HEVC intra pictures HEIC stores (Main, Main 10,
/// Main Still Picture and the 4:0:0/4:2:2/4:4:4 range extensions profiles
/// where feasible).
@internal
abstract final class HevcDecoder {
  /// Decodes one coded picture. [parameterSets] are the raw VPS/SPS/PPS NAL
  /// units (no start codes, no length prefix) from the `hvcC` box; [sample]
  /// is the item data: NAL units each prefixed by a big-endian length of
  /// [nalLengthSize] bytes. Throws a [FormatException] describing the
  /// problem (unsupported feature, corrupt stream) without a file name.
  static YuvImage decode(
    List<Uint8List> parameterSets,
    Uint8List sample, {
    int nalLengthSize = 4,
  }) => throw UnimplementedError();
}
