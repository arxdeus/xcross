// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/svg_geometry.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';

final _lengthPattern = RegExp(
  r'^\s*([+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)\s*([a-zA-Z%]*)\s*$',
);

/// A length in user units; percentages are of [reference]. Null if invalid.
@internal
double? svgLength(String? source, double reference) {
  if (source == null) return null;
  final m = _lengthPattern.firstMatch(source);
  if (m == null) return null;
  final v = double.parse(m[1]!);
  return switch (m[2]!.toLowerCase()) {
    '' || 'px' => v,
    '%' => v * reference / 100,
    'pt' => v * 4 / 3,
    'pc' => v * 16,
    'in' => v * 96,
    'cm' => v * 96 / 2.54,
    'mm' => v * 96 / 25.4,
    'q' => v * 96 / 101.6,
    'em' || 'rem' => v * 16,
    'ex' => v * 8,
    _ => null,
  };
}

@internal
double? svgNumber(String? source) {
  if (source == null) return null;
  final s = source.trim();
  if (s.endsWith('%')) {
    final v = double.tryParse(s.substring(0, s.length - 1));
    return v == null ? null : v / 100;
  }
  return double.tryParse(s);
}

@internal
double svgUnit(double v) => v.isNaN ? 0 : (v < 0 ? 0 : (v > 1 ? 1 : v));

@internal
typedef SvgViewBox = ({double x, double y, double w, double h});
@internal
typedef SvgViewport = ({double w, double h});

@internal
SvgViewBox? svgParseViewBox(String? source) {
  if (source == null) return null;
  final v = svgNumbers(source);
  if (v.length != 4 || !(v[2] > 0) || !(v[3] > 0)) return null;
  return (x: v[0], y: v[1], w: v[2], h: v[3]);
}

/// The viewBox to viewport mapping with `preserveAspectRatio`.
@internal
Affine svgViewBoxTransform(
  SvgViewBox vb,
  String? par,
  double x,
  double y,
  double w,
  double h,
) {
  final words = (par ?? '')
      .trim()
      .split(RegExp(r'\s+'))
      .where((s) => s.isNotEmpty && s != 'defer')
      .toList();
  final align = words.isEmpty ? 'xMidYMid' : words[0];
  final slice = words.length > 1 && words[1] == 'slice';
  var sx = w / vb.w;
  var sy = h / vb.h;
  if (align == 'none') {
    return Affine(sx, 0, 0, sy, x - vb.x * sx, y - vb.y * sy);
  }
  final s = slice ? math.max(sx, sy) : math.min(sx, sy);
  sx = s;
  sy = s;
  var tx = x - vb.x * s;
  var ty = y - vb.y * s;
  final extraX = w - vb.w * s;
  final extraY = h - vb.h * s;
  if (align.contains('xMid')) tx += extraX / 2;
  if (align.contains('xMax')) tx += extraX;
  if (align.contains('YMid')) ty += extraY / 2;
  if (align.contains('YMax')) ty += extraY;
  return Affine(sx, 0, 0, sy, tx, ty);
}
