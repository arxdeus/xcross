// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_image.dart';

// CONTRACT stub: the PDF lane implements it.

/// The first page of a PDF rendered through VectorCanvas.
@internal
final class PdfImage implements VectorImage {
  PdfImage._();

  /// Parses [bytes] of the file [path]. Throws a [FormatException] whose
  /// message starts with [path] when the document can't be used at all.
  /// Features it skips (text, blend modes, ...) are reported once each through
  /// [onWarning], naming [path] and the feature.
  static PdfImage parse(
    Uint8List bytes,
    String path, {
    void Function(String warning)? onWarning,
  }) => throw UnimplementedError();

  @override
  double get width => throw UnimplementedError();

  @override
  double get height => throw UnimplementedError();

  @override
  BitmapSource rasterize(double scale) => throw UnimplementedError();
}
