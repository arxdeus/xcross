// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

// CONTRACT: output of HevcDecoder and Av1Decoder, input of HeifDecoder.

@internal
enum ChromaFormat {
  monochrome(0, 0),
  yuv420(1, 1),
  yuv422(1, 0),
  yuv444(0, 0);

  const ChromaFormat(this.shiftX, this.shiftY);

  /// log2 of the horizontal/vertical chroma subsampling factor.
  final int shiftX;
  final int shiftY;
}

/// Color description from the bitstream (HEVC VUI, AV1 sequence header),
/// using the ITU-T H.273 code points. Null fields were not signalled.
@internal
@immutable
final class YuvColorInfo {
  const YuvColorInfo({
    this.colourPrimaries,
    this.transferCharacteristics,
    this.matrixCoefficients,
    this.fullRange,
  });

  final int? colourPrimaries;
  final int? transferCharacteristics;
  final int? matrixCoefficients;
  final bool? fullRange;
}

/// A decoded, cropped picture. Samples are [bitDepth]-bit values stored one
/// per element, rows tightly packed.
@internal
final class YuvImage {
  YuvImage({
    required this.width,
    required this.height,
    required this.bitDepth,
    required this.chroma,
    required this.y,
    required this.u,
    required this.v,
    this.colorInfo = const YuvColorInfo(),
  });

  /// Luma size in samples, after the conformance window / render size crop.
  final int width;
  final int height;

  /// 8, 10 or 12.
  final int bitDepth;
  final ChromaFormat chroma;

  /// `width * height` luma samples.
  final Uint16List y;

  /// `chromaWidth * chromaHeight` each; empty for [ChromaFormat.monochrome].
  final Uint16List u;
  final Uint16List v;
  final YuvColorInfo colorInfo;

  int get chromaWidth => chroma == ChromaFormat.monochrome
      ? 0
      : (width + (1 << chroma.shiftX) - 1) >> chroma.shiftX;
  int get chromaHeight => chroma == ChromaFormat.monochrome
      ? 0
      : (height + (1 << chroma.shiftY) - 1) >> chroma.shiftY;
}
