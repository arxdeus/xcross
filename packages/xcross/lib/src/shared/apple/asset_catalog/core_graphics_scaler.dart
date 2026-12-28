// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image_codec/shared/bitmap_source.dart';
import 'package:meta/meta.dart';

/// Downscales like CoreGraphics at high interpolation quality, which is how
/// `actool` derives the smaller icons from a 1024 px one.
///
/// Measured against `CGContextDrawImage`: a two-lobed Lanczos filter in 14-bit
/// fixed point, rows first, rounded to 8 bits in between. The corner pixels of
/// both images share their centers, so the step is `(from - 1) / (to - 1)`.
@internal
abstract final class CoreGraphicsScaler {
  static const _one = 1 << 14;

  static BitmapSource scale(BitmapSource source, int width, int height) {
    if (source.width == width && source.height == height) return source;
    final rows = Uint8List(width * source.height * 4);
    _resample(
      source.bgra,
      rows,
      filters: _filters(source.width, width),
      lines: source.height,
      step: 4,
      fromLine: source.width * 4,
      toLine: width * 4,
    );
    final out = Uint8List(width * height * 4);
    _resample(
      rows,
      out,
      filters: _filters(source.height, height),
      lines: width,
      step: width * 4,
      fromLine: 4,
      toLine: 4,
    );
    // The filter overshoots, and premultiplied colors never exceed alpha.
    var opaque = true;
    for (var i = 0; i < out.length; i += 4) {
      final color = math.max(out[i], math.max(out[i + 1], out[i + 2]));
      if (color > out[i + 3]) out[i + 3] = color;
      if (out[i + 3] != 255) opaque = false;
    }
    return BitmapSource(
      width: width,
      height: height,
      opaque: opaque,
      bgra: out,
    );
  }

  /// Filters [lines] lines whose pixels lie [step] bytes apart.
  static void _resample(
    Uint8List from,
    Uint8List to, {
    required List<({int first, Int32List weights})> filters,
    required int lines,
    required int step,
    required int fromLine,
    required int toLine,
  }) {
    for (var line = 0; line < lines; line++) {
      for (var i = 0; i < filters.length; i++) {
        final (:first, :weights) = filters[i];
        for (var channel = 0; channel < 4; channel++) {
          var sum = _one ~/ 2;
          var at = line * fromLine + first * step + channel;
          for (final weight in weights) {
            sum += weight * from[at];
            at += step;
          }
          final value = sum >> 14;
          to[line * toLine + i * step + channel] = value < 0
              ? 0
              : value > 255
              ? 255
              : value;
        }
      }
    }
  }

  /// The source pixels and weights behind each of the [to] output pixels.
  static List<({int first, Int32List weights})> _filters(int from, int to) {
    final step = to > 1 ? (from - 1) / (to - 1) : from.toDouble();
    final radius = 2 * math.max(step, 1);
    return [for (var i = 0; i < to; i++) _filter(i * step, radius, from)];
  }

  static ({int first, Int32List weights}) _filter(
    double center,
    num radius,
    int size,
  ) {
    final start = (center - radius).floor();
    final end = (center + radius).ceil();
    final nearest = (center + 0.5).floor();
    final exact = [
      for (var i = start; i <= end; i++)
        // CoreGraphics gives the nearest pixel the filter's peak.
        if (i == nearest) 1.0 else _lanczos((i - center) / radius * 2),
    ];
    final total = exact.reduce((a, b) => a + b);
    final fixed = [for (final w in exact) (w / total * _one + 0.5).floor()];
    fixed[nearest - start] += _one - fixed.reduce((a, b) => a + b);

    // Pixels past the border repeat the border.
    final first = start.clamp(0, size - 1);
    final weights = Int32List(end.clamp(0, size - 1) - first + 1);
    for (var i = start; i <= end; i++) {
      weights[i.clamp(0, size - 1) - first] += fixed[i - start];
    }
    return (first: first, weights: weights);
  }

  static double _lanczos(double x) {
    if (x.abs() >= 2) return 0;
    if (x == 0) return 1;
    final t = math.pi * x;
    return 2 * math.sin(t) * math.sin(t / 2) / (t * t);
  }
}
