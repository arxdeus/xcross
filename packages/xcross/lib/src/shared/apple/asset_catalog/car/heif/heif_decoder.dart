// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';

// CONTRACT stub: the HEIF container lane implements it.

/// Decodes the primary image of a HEIF file: HEIC (HEVC) and AVIF (AV1),
/// including grid images, alpha auxiliary images, `irot`/`imir`/`clap`
/// transforms and `colr`/bitstream YCbCr matrices.
@internal
abstract final class HeifDecoder {
  /// Throws a [FormatException] whose message starts with [path].
  static BitmapSource decode(Uint8List bytes, String path) =>
      throw UnimplementedError();
}
