// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/heif_color.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/yuv_image.dart';

/// An 8-bit raster with [channels] interleaved samples per pixel (3 = RGB,
/// 1 = gray/alpha), rows tightly packed.
@internal
final class Raster {
  Raster(this.width, this.height, this.channels)
    : data = Uint8List(width * height * channels);

  Raster.of(this.width, this.height, this.channels, this.data);

  final int width;
  final int height;
  final int channels;
  final Uint8List data;
}

/// Converts decoded YCbCr pictures to 8-bit RGB or alpha rasters.
@internal
abstract final class YuvConverter {
  /// Luma/chroma weights (Kr, Kb) per H.273 MatrixCoefficients.
  static (double, double)? _weights(int matrix) => switch (matrix) {
    1 => (0.2126, 0.0722),
    4 => (0.30, 0.11),
    5 || 6 => (0.299, 0.114),
    7 => (0.212, 0.087),
    9 || 10 => (0.2627, 0.0593),
    _ => null,
  };

  /// Converts [image] to RGB. [matrix] and [fullRange] override the
  /// bitstream values (from a `colr` nclx box); unspecified values default
  /// to BT.601 limited range, like libheif.
  static Raster toRgb(
    YuvImage image, {
    int? matrix,
    bool? fullRange,
    HeifColorTransform? transform,
    int? visibleWidth,
    int? visibleHeight,
    void Function(double r, double g, double b, Uint8List out, int o)?
    unclipped,
  }) {
    final info = image.colorInfo;
    final mc = matrix ?? info.matrixCoefficients ?? 2;
    final full = fullRange ?? info.fullRange ?? false;
    final w = image.width;
    final h = image.height;
    final out = Raster(w, h, 3);
    final o = out.data;
    final bd = image.bitDepth;
    final maxV = (1 << bd) - 1;
    final scale = 1 << (bd - 8);
    // Normalizers to Y in [0,1], C in [-0.5,0.5].
    final yOff = full ? 0.0 : 16.0 * scale;
    final yMul = 1 / (full ? maxV : 219.0 * scale);
    final cOff = (1 << (bd - 1)).toDouble();
    final cMul = 1 / (full ? maxV : 224.0 * scale);
    final ys = image.y;
    if (image.chroma == ChromaFormat.monochrome) {
      for (var i = 0; i < w * h; i++) {
        final v = _clip((ys[i] - yOff) * yMul);
        o[i * 3] = v;
        o[i * 3 + 1] = v;
        o[i * 3 + 2] = v;
      }
      return out;
    }
    final sx = image.chroma.shiftX;
    final sy = image.chroma.shiftY;
    final cw = image.chromaWidth;
    // Chroma is interpolated only within the visible area (a grid tile
    // cut by the grid's size), like ImageIO: the encoder's padding
    // beyond it must not bleed into the edge pixels.
    int edge(int? visible, int n, int shift) => visible == null
        ? n
        : ((visible + (1 << shift) - 1) >> shift).clamp(1, n);
    final cwv = edge(visibleWidth, cw, sx);
    final chv = edge(visibleHeight, image.chromaHeight, sy);
    final us = _upsample(image.u, cw, cwv, chv, w, h, sx, sy);
    final vs = _upsample(image.v, cw, cwv, chv, w, h, sx, sy);
    final weights = _weights(mc);
    var p = 0;
    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        final yy = ys[row + x];
        final ci = row + x;
        if (mc == 0) {
          // Identity (GBR): Y = G, Cb = B, Cr = R, all luma-scaled.
          o[p] = _clip((vs[ci] - yOff) * yMul);
          o[p + 1] = _clip((yy - yOff) * yMul);
          o[p + 2] = _clip((us[ci] - yOff) * yMul);
        } else {
          final (kr, kb) = weights ?? (0.299, 0.114);
          final kg = 1 - kr - kb;
          final yf = (yy - yOff) * yMul;
          final cb = (us[ci] - cOff) * cMul;
          final cr = (vs[ci] - cOff) * cMul;
          final r = yf + 2 * (1 - kr) * cr;
          final b = yf + 2 * (1 - kb) * cb;
          final g = (yf - kr * r - kb * b) / kg;
          if (unclipped != null) {
            unclipped(r, g, b, o, p);
          } else if (transform != null) {
            transform.apply(r, g, b, o, p);
          } else {
            o[p] = _clip(r);
            o[p + 1] = _clip(g);
            o[p + 2] = _clip(b);
          }
        }
        p += 3;
      }
    }
    return out;
  }

  /// Converts the luma plane of an alpha auxiliary image to 8-bit alpha.
  /// Alpha is full range unless [fullRange] (or the bitstream) says not.
  static Raster toAlpha(YuvImage image, {bool? fullRange}) {
    final full = fullRange ?? image.colorInfo.fullRange ?? true;
    final bd = image.bitDepth;
    final scale = 1 << (bd - 8);
    final off = full ? 0.0 : 16.0 * scale;
    final mul = 1 / (full ? (1 << bd) - 1 : 219.0 * scale);
    final n = image.width * image.height;
    final out = Raster(image.width, image.height, 1);
    for (var i = 0; i < n; i++) {
      out.data[i] = _clip((image.y[i] - off) * mul);
    }
    return out;
  }

  /// Bilinear chroma upsampling to luma size. Horizontal siting is
  /// co-sited with even luma columns (MPEG-2/HEVC default "left"),
  /// vertical siting is co-sited with even luma rows like ImageIO.
  static Uint16List _upsample(
    Uint16List c,
    int stride,
    int cw,
    int ch,
    int w,
    int h,
    int sx,
    int sy,
  ) {
    if (sx == 0 && sy == 0) return c;
    final out = Uint16List(w * h);
    // Per-row/column source index pairs and 1/16 weights.
    final x0 = Int32List(w);
    final x1 = Int32List(w);
    final xf = Int32List(w);
    for (var x = 0; x < w; x++) {
      if (sx == 0) {
        x0[x] = x;
        x1[x] = x;
      } else {
        // Position x/2 in chroma samples, in 1/16 units.
        final p = x * 8;
        final i = p >> 4;
        x0[x] = i < cw ? i : cw - 1;
        x1[x] = i + 1 < cw ? i + 1 : cw - 1;
        xf[x] = p & 15;
      }
    }
    for (var y = 0; y < h; y++) {
      int r0;
      int r1;
      int yf;
      if (sy == 0) {
        r0 = y;
        r1 = y;
        yf = 0;
      } else {
        // Position y / 2 in chroma rows (co-sited, "top-left"), in 1/16
        // units: what ImageIO does, within 2 levels on sips HEICs where
        // centered siting was off by up to 5.
        final p = y * 8;
        if (p < 0) {
          r0 = 0;
          r1 = 0;
          yf = 0;
        } else {
          final i = p >> 4;
          r0 = i < ch ? i : ch - 1;
          r1 = i + 1 < ch ? i + 1 : ch - 1;
          yf = p & 15;
        }
      }
      final a = r0 * stride;
      final b = r1 * stride;
      final o = y * w;
      for (var x = 0; x < w; x++) {
        final fx = xf[x];
        final top = c[a + x0[x]] * (16 - fx) + c[a + x1[x]] * fx;
        final bot = c[b + x0[x]] * (16 - fx) + c[b + x1[x]] * fx;
        out[o + x] = (top * (16 - yf) + bot * yf + 128) >> 8;
      }
    }
    return out;
  }

  static int _clip(double v) {
    if (!(v > 0)) return 0;
    if (v >= 1) return 255;
    return (v * 255 + 0.5).toInt();
  }
}
