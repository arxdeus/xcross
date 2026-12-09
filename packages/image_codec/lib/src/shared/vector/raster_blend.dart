// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';

/// Separable and non-separable blend modes of PDF 32000 11.3.5 and
/// Compositing and Blending Level 1 (SVG/CSS `mix-blend-mode`).
@internal
enum BlendMode {
  normal,
  multiply,
  screen,
  overlay,
  darken,
  lighten,
  colorDodge,
  colorBurn,
  hardLight,
  softLight,
  difference,
  exclusion,
  hue,
  saturation,
  color,
  luminosity,
}

/// Composites premultiplied source (sr, sg, sb, sa) onto the premultiplied
/// RGBA pixel of [dst] at [o] with [mode], source-over.
@internal
void blendPixel(
  Float32List dst,
  int o,
  double sr,
  double sg,
  double sb,
  double sa,
  BlendMode mode,
) {
  if (sa <= 0) return;
  final da = dst[o + 3];
  if (mode == BlendMode.normal || da <= 0) {
    final inv = 1 - sa;
    dst[o] = sr + dst[o] * inv;
    dst[o + 1] = sg + dst[o + 1] * inv;
    dst[o + 2] = sb + dst[o + 2] * inv;
    dst[o + 3] = sa + da * inv;
    return;
  }
  final dr = dst[o];
  final dg = dst[o + 1];
  final db = dst[o + 2];
  // Non-premultiplied colors.
  final csr = sr / sa;
  final csg = sg / sa;
  final csb = sb / sa;
  final cbr = dr / da;
  final cbg = dg / da;
  final cbb = db / da;
  double br;
  double bg;
  double bb;
  if (mode.index < BlendMode.hue.index) {
    br = _separable(mode, cbr, csr);
    bg = _separable(mode, cbg, csg);
    bb = _separable(mode, cbb, csb);
  } else {
    final out = _nonSeparable(mode, cbr, cbg, cbb, csr, csg, csb);
    br = out.$1;
    bg = out.$2;
    bb = out.$3;
  }
  final both = sa * da;
  final isa = 1 - sa;
  final ida = 1 - da;
  dst[o] = sr * ida + dr * isa + both * br;
  dst[o + 1] = sg * ida + dg * isa + both * bg;
  dst[o + 2] = sb * ida + db * isa + both * bb;
  dst[o + 3] = sa + da - both;
}

double _separable(BlendMode mode, double cb, double cs) {
  switch (mode) {
    case BlendMode.normal:
      return cs;
    case BlendMode.multiply:
      return cb * cs;
    case BlendMode.screen:
      return cb + cs - cb * cs;
    case BlendMode.overlay:
      return _hardLight(cs, cb);
    case BlendMode.darken:
      return math.min(cb, cs);
    case BlendMode.lighten:
      return math.max(cb, cs);
    case BlendMode.colorDodge:
      if (cb <= 0) return 0;
      if (cs >= 1) return 1;
      return math.min(1, cb / (1 - cs));
    case BlendMode.colorBurn:
      if (cb >= 1) return 1;
      if (cs <= 0) return 0;
      return 1 - math.min(1, (1 - cb) / cs);
    case BlendMode.hardLight:
      return _hardLight(cb, cs);
    case BlendMode.softLight:
      if (cs <= 0.5) return cb - (1 - 2 * cs) * cb * (1 - cb);
      final d = cb <= 0.25 ? ((16 * cb - 12) * cb + 4) * cb : math.sqrt(cb);
      return cb + (2 * cs - 1) * (d - cb);
    case BlendMode.difference:
      return (cb - cs).abs();
    case BlendMode.exclusion:
      return cb + cs - 2 * cb * cs;
    case BlendMode.hue:
    case BlendMode.saturation:
    case BlendMode.color:
    case BlendMode.luminosity:
      return cs;
  }
}

double _hardLight(double cb, double cs) =>
    cs <= 0.5 ? cb * 2 * cs : cb + (2 * cs - 1) - cb * (2 * cs - 1);

double _lum(double r, double g, double b) => 0.3 * r + 0.59 * g + 0.11 * b;

(double, double, double) _clipColor(double r, double g, double b) {
  final l = _lum(r, g, b);
  final n = math.min(r, math.min(g, b));
  final x = math.max(r, math.max(g, b));
  var (cr, cg, cb) = (r, g, b);
  if (n < 0 && l - n != 0) {
    cr = l + (cr - l) * l / (l - n);
    cg = l + (cg - l) * l / (l - n);
    cb = l + (cb - l) * l / (l - n);
  }
  if (x > 1 && x - l != 0) {
    cr = l + (cr - l) * (1 - l) / (x - l);
    cg = l + (cg - l) * (1 - l) / (x - l);
    cb = l + (cb - l) * (1 - l) / (x - l);
  }
  return (cr, cg, cb);
}

(double, double, double) _setLum(double r, double g, double b, double l) {
  final d = l - _lum(r, g, b);
  return _clipColor(r + d, g + d, b + d);
}

double _sat(double r, double g, double b) =>
    math.max(r, math.max(g, b)) - math.min(r, math.min(g, b));

(double, double, double) _setSat(double r, double g, double b, double s) {
  final mx = math.max(r, math.max(g, b));
  final mn = math.min(r, math.min(g, b));
  if (mx <= mn) return (0, 0, 0);
  double f(double c) => c == mx
      ? s
      : c == mn
      ? 0
      : (c - mn) * s / (mx - mn);
  // Ties: the max wins over the mid, matching the spec's ordering.
  return (f(r), f(g), f(b));
}

(double, double, double) _nonSeparable(
  BlendMode mode,
  double br,
  double bg,
  double bb,
  double sr,
  double sg,
  double sb,
) {
  switch (mode) {
    case BlendMode.hue:
      final (r, g, b) = _setSat(sr, sg, sb, _sat(br, bg, bb));
      return _setLum(r, g, b, _lum(br, bg, bb));
    case BlendMode.saturation:
      final (r, g, b) = _setSat(br, bg, bb, _sat(sr, sg, sb));
      return _setLum(r, g, b, _lum(br, bg, bb));
    case BlendMode.color:
      return _setLum(sr, sg, sb, _lum(br, bg, bb));
    default:
      return _setLum(br, bg, bb, _lum(sr, sg, sb));
  }
}
