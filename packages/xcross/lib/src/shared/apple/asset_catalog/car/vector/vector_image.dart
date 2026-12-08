// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';

// CONTRACT: implemented by SvgImage (svg_image.dart) and PdfImage
// (pdf_image.dart), consumed by the asset catalog compiler.

/// A parsed vector image (SVG or the first page of a PDF).
@internal
abstract interface class VectorImage {
  /// Intrinsic size in points (SVG: width/height or the viewBox size; PDF:
  /// the CropBox, falling back to the MediaBox, after /Rotate).
  double get width;
  double get height;

  /// Rasterizes at [scale] pixels per point: a
  /// `(width * scale).round()` x `(height * scale).round()` bitmap (at
  /// least 1x1).
  BitmapSource rasterize(double scale);
}
