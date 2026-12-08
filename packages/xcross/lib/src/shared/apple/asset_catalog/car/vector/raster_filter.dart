// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/raster_blend.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';

/// A premultiplied float RGBA raster (layer buffers, filter results).
@internal
final class RasterImage {
  RasterImage(this.width, this.height, [Float32List? pixels])
    : pixels = pixels ?? Float32List(width * height * 4);

  /// SVG `SourceAlpha`: black with the alpha of [source].
  factory RasterImage.alphaOf(RasterImage source) {
    final out = RasterImage(source.width, source.height);
    final s = source.pixels;
    for (var i = 3; i < s.length; i += 4) {
      out.pixels[i] = s[i];
    }
    return out;
  }

  final int width;
  final int height;
  final Float32List pixels;

  RasterImage copy() =>
      RasterImage(width, height, Float32List.fromList(pixels));
}

/// Turns the layer content (SVG `SourceGraphic`) into the filtered result.
@internal
typedef LayerFilter = RasterImage Function(RasterImage sourceGraphic);

/// feComposite operators.
@internal
enum CompositeOperator { over, inside, out, atop, xor, arithmetic }

/// feGaussianBlur with standard deviations in device pixels, using the
/// three box blurs the SVG specification allows (exact Gaussian below 2).
@internal
RasterImage gaussianBlur(RasterImage image, double sx, double sy) {
  final out = image.copy();
  if (sx > 0) _blurAxis(out, sx, horizontal: true);
  if (sy > 0) _blurAxis(out, sy, horizontal: false);
  return out;
}

void _blurAxis(RasterImage img, double sigma, {required bool horizontal}) {
  final len = horizontal ? img.width : img.height;
  final lines = horizontal ? img.height : img.width;
  final stride = horizontal ? 4 : img.width * 4;
  final step = horizontal ? img.width * 4 : 4;
  final a = Float64List(len * 4);
  final b = Float64List(len * 4);
  final p = img.pixels;
  if (sigma < 2) {
    final radius = (sigma * 3).ceil();
    final kernel = Float64List(radius * 2 + 1);
    var sum = 0.0;
    for (var i = -radius; i <= radius; i++) {
      sum += kernel[i + radius] = math.exp(-i * i / (2 * sigma * sigma));
    }
    for (var i = 0; i < kernel.length; i++) {
      kernel[i] /= sum;
    }
    for (var line = 0; line < lines; line++) {
      final base = line * step;
      for (var i = 0; i < len; i++) {
        for (var c = 0; c < 4; c++) {
          a[i * 4 + c] = p[base + i * stride + c];
        }
      }
      for (var i = 0; i < len; i++) {
        for (var c = 0; c < 4; c++) {
          var v = 0.0;
          for (var k = -radius; k <= radius; k++) {
            final j = i + k;
            if (j < 0 || j >= len) continue;
            v += a[j * 4 + c] * kernel[k + radius];
          }
          p[base + i * stride + c] = v;
        }
      }
    }
    return;
  }
  final d = (sigma * 3 * math.sqrt(2 * math.pi) / 4 + 0.5).floor();
  // (left extent, right extent) per pass.
  final passes = d.isOdd
      ? [(d ~/ 2, d ~/ 2), (d ~/ 2, d ~/ 2), (d ~/ 2, d ~/ 2)]
      : [(d ~/ 2, d ~/ 2 - 1), (d ~/ 2 - 1, d ~/ 2), (d ~/ 2, d ~/ 2)];
  for (var line = 0; line < lines; line++) {
    final base = line * step;
    for (var i = 0; i < len; i++) {
      for (var c = 0; c < 4; c++) {
        a[i * 4 + c] = p[base + i * stride + c];
      }
    }
    var src = a;
    var dst = b;
    for (final (left, right) in passes) {
      final size = left + right + 1;
      for (var c = 0; c < 4; c++) {
        var acc = 0.0;
        for (var j = -left; j <= right; j++) {
          if (j >= 0 && j < len) acc += src[j * 4 + c];
        }
        for (var i = 0; i < len; i++) {
          dst[i * 4 + c] = acc / size;
          final add = i + right + 1;
          final remove = i - left;
          if (add < len) acc += src[add * 4 + c];
          if (remove >= 0) acc -= src[remove * 4 + c];
        }
      }
      final t = src;
      src = dst;
      dst = t;
    }
    for (var i = 0; i < len; i++) {
      for (var c = 0; c < 4; c++) {
        p[base + i * stride + c] = src[i * 4 + c];
      }
    }
  }
}

/// feOffset by device pixels (rounded to whole pixels when integral,
/// bilinear otherwise).
@internal
RasterImage offset(RasterImage image, double dx, double dy) {
  final out = RasterImage(image.width, image.height);
  final w = image.width;
  final h = image.height;
  final s = image.pixels;
  final ix = dx.floor();
  final iy = dy.floor();
  final fx = dx - ix;
  final fy = dy - iy;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final o = (y * w + x) * 4;
      for (var j = 0; j < 4; j++) {
        // Sample (x - dx, y - dy) bilinearly.
        final sx = x - ix - (j & 1);
        final sy = y - iy - (j >> 1);
        if (sx < 0 || sy < 0 || sx >= w || sy >= h) continue;
        final wt = ((j & 1) == 1 ? fx : 1 - fx) * ((j >> 1) == 1 ? fy : 1 - fy);
        if (wt == 0) continue;
        final q = (sy * w + sx) * 4;
        out.pixels[o] += s[q] * wt;
        out.pixels[o + 1] += s[q + 1] * wt;
        out.pixels[o + 2] += s[q + 2] * wt;
        out.pixels[o + 3] += s[q + 3] * wt;
      }
    }
  }
  return out;
}

/// feFlood with a non-premultiplied sRGB color (components 0..1).
@internal
RasterImage flood(int width, int height, VectorColor color) {
  final out = RasterImage(width, height);
  final a = color.alpha.clamp(0.0, 1.0);
  final red = color.red;
  final green = color.green;
  final blue = color.blue;
  final p = out.pixels;
  for (var i = 0; i < p.length; i += 4) {
    p[i] = red * a;
    p[i + 1] = green * a;
    p[i + 2] = blue * a;
    p[i + 3] = a;
  }
  return out;
}

/// feColorMatrix with a row-major 4x5 [matrix] on non-premultiplied
/// values (sRGB).
@internal
RasterImage colorMatrix(RasterImage image, List<double> matrix) {
  if (matrix.length != 20) {
    throw ArgumentError.value(matrix.length, 'matrix', 'needs 20 values');
  }
  final out = RasterImage(image.width, image.height);
  final s = image.pixels;
  final d = out.pixels;
  final m = matrix;
  for (var i = 0; i < s.length; i += 4) {
    final a = s[i + 3];
    final r = a > 0 ? s[i] / a : 0.0;
    final g = a > 0 ? s[i + 1] / a : 0.0;
    final b = a > 0 ? s[i + 2] / a : 0.0;
    final na = (m[15] * r + m[16] * g + m[17] * b + m[18] * a + m[19]).clamp(
      0.0,
      1.0,
    );
    if (na <= 0) continue;
    d[i] =
        (m[0] * r + m[1] * g + m[2] * b + m[3] * a + m[4]).clamp(0.0, 1.0) * na;
    d[i + 1] =
        (m[5] * r + m[6] * g + m[7] * b + m[8] * a + m[9]).clamp(0.0, 1.0) * na;
    d[i + 2] =
        (m[10] * r + m[11] * g + m[12] * b + m[13] * a + m[14]).clamp(
          0.0,
          1.0,
        ) *
        na;
    d[i + 3] = na;
  }
  return out;
}

/// The `saturate` feColorMatrix as a 4x5 matrix.
@internal
List<double> saturateMatrix(double s) => [
  0.213 + 0.787 * s, 0.715 - 0.715 * s, 0.072 - 0.072 * s, 0, 0, //
  0.213 - 0.213 * s, 0.715 + 0.285 * s, 0.072 - 0.072 * s, 0, 0,
  0.213 - 0.213 * s, 0.715 - 0.715 * s, 0.072 + 0.928 * s, 0, 0,
  0, 0, 0, 1, 0,
];

/// The `hueRotate` feColorMatrix as a 4x5 matrix.
@internal
List<double> hueRotateMatrix(double degrees) {
  final r = degrees * math.pi / 180;
  final c = math.cos(r);
  final s = math.sin(r);
  return [
    0.213 + c * 0.787 - s * 0.213,
    0.715 - c * 0.715 - s * 0.715,
    0.072 - c * 0.072 + s * 0.928,
    0, 0, //
    0.213 - c * 0.213 + s * 0.143,
    0.715 + c * 0.285 + s * 0.140,
    0.072 - c * 0.072 - s * 0.283,
    0, 0,
    0.213 - c * 0.213 - s * 0.787,
    0.715 - c * 0.715 + s * 0.715,
    0.072 + c * 0.928 + s * 0.072,
    0, 0,
    0, 0, 0, 1, 0,
  ];
}

/// The `luminanceToAlpha` feColorMatrix.
@internal
const List<double> luminanceToAlphaMatrix = [
  0, 0, 0, 0, 0, //
  0, 0, 0, 0, 0,
  0, 0, 0, 0, 0,
  0.2125, 0.7154, 0.0721, 0, 0,
];

/// feComposite of [a] (`in`) with [b] (`in2`).
@internal
RasterImage composite(
  RasterImage a,
  RasterImage b,
  CompositeOperator op, {
  double k1 = 0,
  double k2 = 0,
  double k3 = 0,
  double k4 = 0,
}) {
  final out = RasterImage(a.width, a.height);
  final s = a.pixels;
  final d = b.pixels;
  final o = out.pixels;
  for (var i = 0; i < o.length; i += 4) {
    final sa = s[i + 3];
    final da = d[i + 3];
    if (op == CompositeOperator.arithmetic) {
      for (var c = 0; c < 4; c++) {
        o[i +
            c] = (k1 * s[i + c] * d[i + c] + k2 * s[i + c] + k3 * d[i + c] + k4)
            .clamp(0.0, 1.0);
      }
      // Keep premultiplied colors valid.
      for (var c = 0; c < 3; c++) {
        if (o[i + c] > o[i + 3]) o[i + c] = o[i + 3];
      }
      continue;
    }
    final (fa, fb) = switch (op) {
      CompositeOperator.over => (1.0, 1 - sa),
      CompositeOperator.inside => (da, 0.0),
      CompositeOperator.out => (1 - da, 0.0),
      CompositeOperator.atop => (da, 1 - sa),
      CompositeOperator.xor => (1 - da, 1 - sa),
      CompositeOperator.arithmetic => (0.0, 0.0),
    };
    for (var c = 0; c < 4; c++) {
      o[i + c] = s[i + c] * fa + d[i + c] * fb;
    }
  }
  return out;
}

/// feMerge: [layers] composited source-over in order (first at bottom).
@internal
RasterImage merge(List<RasterImage> layers) {
  final out = layers.first.copy();
  for (final layer in layers.skip(1)) {
    _over(out, layer, BlendMode.normal);
  }
  return out;
}

/// feBlend: [a] (`in`) blended onto [b] (`in2`) with [mode].
@internal
RasterImage blend(RasterImage a, RasterImage b, BlendMode mode) {
  final out = b.copy();
  _over(out, a, mode);
  return out;
}

void _over(RasterImage dst, RasterImage src, BlendMode mode) {
  final s = src.pixels;
  for (var i = 0; i < s.length; i += 4) {
    blendPixel(dst.pixels, i, s[i], s[i + 1], s[i + 2], s[i + 3], mode);
  }
}

/// feDropShadow: a blurred, offset, colored copy of the alpha under
/// [image].
@internal
RasterImage dropShadow(
  RasterImage image,
  double dx,
  double dy,
  double sx,
  double sy,
  VectorColor color,
) {
  final shadow = offset(gaussianBlur(image, sx, sy), dx, dy);
  final p = shadow.pixels;
  for (var i = 0; i < p.length; i += 4) {
    final a = p[i + 3] * color.alpha;
    p[i] = color.red * a;
    p[i + 1] = color.green * a;
    p[i + 2] = color.blue * a;
    p[i + 3] = a;
  }
  return merge([shadow, image]);
}
