// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/raster_blend.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/raster_filter.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/svg_dom.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/svg_geometry.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/svg_values.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';

/// Filter primitives this renderer implements.
@internal
const svgSupportedFilterPrimitives = {
  'feGaussianBlur',
  'feOffset',
  'feFlood',
  'feColorMatrix',
  'feComposite',
  'feMerge',
  'feBlend',
  'feDropShadow',
  'feComponentTransfer',
  'feMorphology',
  'feTile',
};

/// Parses a CSS `mix-blend-mode` / feBlend `mode` keyword.
@internal
BlendMode? svgBlendMode(String? source) => switch (source?.trim()) {
  'normal' => BlendMode.normal,
  'multiply' => BlendMode.multiply,
  'screen' => BlendMode.screen,
  'overlay' => BlendMode.overlay,
  'darken' => BlendMode.darken,
  'lighten' => BlendMode.lighten,
  'color-dodge' => BlendMode.colorDodge,
  'color-burn' => BlendMode.colorBurn,
  'hard-light' => BlendMode.hardLight,
  'soft-light' => BlendMode.softLight,
  'difference' => BlendMode.difference,
  'exclusion' => BlendMode.exclusion,
  'hue' => BlendMode.hue,
  'saturation' => BlendMode.saturation,
  'color' => BlendMode.color,
  'luminosity' => BlendMode.luminosity,
  _ => null,
};

/// Everything a filter needs from the renderer.
@internal
final class SvgFilterContext {
  SvgFilterContext({
    required this.chain,
    required this.ctm,
    required this.bbox,
    required this.viewport,
    required this.prop,
    required this.floodColor,
  });

  /// The `<filter>` element followed by the filters it inherits from.
  final List<SvgNode> chain;

  /// User space of the filtered element to device pixels.
  final Affine ctm;
  final SvgBox? bbox;
  final SvgViewport viewport;

  /// A non-inherited property of a node, with CSS keywords resolved.
  final String? Function(SvgNode node, String name) prop;

  /// `flood-color` x `flood-opacity` of a primitive.
  final VectorColor Function(SvgNode primitive) floodColor;
}

typedef _Rect = ({int x0, int y0, int x1, int y1});

/// Builds the filter, or returns null when the element must not be drawn
/// (empty filter region).
@internal
LayerFilter? svgBuildFilter(SvgFilterContext context) {
  final chain = context.chain;
  String? attr(String name) {
    for (final n in chain) {
      final v = n.attrs[name];
      if (v != null) return v;
    }
    return null;
  }

  final primitivesSource = chain.firstWhere(
    (n) => n.children.isNotEmpty,
    orElse: () => chain.first,
  );
  final primitives = primitivesSource.children
      .where((n) => n.tag.startsWith('fe'))
      .toList();
  final bbox = context.bbox;
  final vp = context.viewport;
  final obb = attr('filterUnits') != 'userSpaceOnUse';
  final primitiveObb = attr('primitiveUnits') == 'objectBoundingBox';
  if ((obb || primitiveObb) && bbox == null) return null;
  final bw = bbox == null ? 0.0 : bbox.x1 - bbox.x0;
  final bh = bbox == null ? 0.0 : bbox.y1 - bbox.y0;

  double coord(
    String? raw,
    String fallback,
    double ref, {
    required bool box,
    required bool x,
  }) {
    final s = raw ?? fallback;
    if (box) {
      final v = svgNumber(s) ?? svgLength(s, 1) ?? 0;
      return x ? bbox!.x0 + v * bw : bbox!.y0 + v * bh;
    }
    return svgLength(s, ref) ?? 0;
  }

  double size(
    String? raw,
    String fallback,
    double ref, {
    required bool box,
    required bool x,
  }) {
    final s = raw ?? fallback;
    if (box) return (svgNumber(s) ?? svgLength(s, 1) ?? 0) * (x ? bw : bh);
    return svgLength(s, ref) ?? 0;
  }

  final rx = coord(attr('x'), '-10%', vp.w, box: obb, x: true);
  final ry = coord(attr('y'), '-10%', vp.h, box: obb, x: false);
  final rw = size(attr('width'), '120%', vp.w, box: obb, x: true);
  final rh = size(attr('height'), '120%', vp.h, box: obb, x: false);
  if (rw <= 0 || rh <= 0) return null;

  final ctm = context.ctm;
  _Rect deviceRect(double x, double y, double w, double h) {
    final b = svgMapBox((x0: x, y0: y, x1: x + w, y1: y + h), ctm);
    return (
      x0: b.x0.floor(),
      y0: b.y0.floor(),
      x1: b.x1.ceil(),
      y1: b.y1.ceil(),
    );
  }

  final region = deviceRect(rx, ry, rw, rh);
  final scaleX = math.sqrt(ctm.a * ctm.a + ctm.b * ctm.b);
  final scaleY = math.sqrt(ctm.c * ctm.c + ctm.d * ctm.d);

  /// Primitive lengths (stdDeviation, radius) to device pixels.
  (double, double) deviceSize(double x, double y) {
    final ux = primitiveObb ? x * bw : x;
    final uy = primitiveObb ? y * bh : y;
    return (ux * scaleX, uy * scaleY);
  }

  (double, double) deviceOffset(double dx, double dy) {
    final ux = primitiveObb ? dx * bw : dx;
    final uy = primitiveObb ? dy * bh : dy;
    return (ctm.a * ux + ctm.c * uy, ctm.b * ux + ctm.d * uy);
  }

  _Rect subregion(SvgNode p) {
    double? get(String name, double ref, bool x, {bool isSize = false}) {
      final raw = p.attrs[name];
      if (raw == null) return null;
      return isSize
          ? size(raw, raw, ref, box: primitiveObb, x: x)
          : coord(raw, raw, ref, box: primitiveObb, x: x);
    }

    final x = get('x', vp.w, true) ?? rx;
    final y = get('y', vp.h, false) ?? ry;
    final w = get('width', vp.w, true, isSize: true) ?? rx + rw - x;
    final h = get('height', vp.h, false, isSize: true) ?? ry + rh - y;
    final r = deviceRect(x, y, w, h);
    return (
      x0: math.max(r.x0, region.x0),
      y0: math.max(r.y0, region.y0),
      x1: math.min(r.x1, region.x1),
      y1: math.min(r.y1, region.y1),
    );
  }

  final linear =
      (context.prop(primitivesSource, 'color-interpolation-filters') ??
          'linearRGB') !=
      'sRGB';

  return (source) {
    final w = source.width;
    final h = source.height;
    final graphic = linear ? _toLinear(source) : source;
    RasterImage? alpha;
    final results = <String, RasterImage>{};
    RasterImage? last;

    RasterImage input(String? name) {
      switch (name?.trim()) {
        case null || '':
          return last ?? graphic;
        case 'SourceGraphic':
          return graphic;
        case 'SourceAlpha':
          return alpha ??= RasterImage.alphaOf(graphic);
        case 'BackgroundImage' ||
            'BackgroundAlpha' ||
            'FillPaint' ||
            'StrokePaint':
          return RasterImage(w, h);
        case final String n:
          return results[n] ?? last ?? graphic;
      }
    }

    VectorColor flood(SvgNode p) {
      final c = context.floodColor(p);
      return linear ? _linearColor(c) : c;
    }

    for (final p in primitives) {
      final a = p.attrs;
      final nums = svgNumbers(a['stdDeviation'] ?? '0');
      final RasterImage out;
      switch (p.tag) {
        case 'feGaussianBlur':
          final (sx, sy) = deviceSize(
            nums.isEmpty ? 0 : nums[0],
            nums.length > 1 ? nums[1] : (nums.isEmpty ? 0 : nums[0]),
          );
          final src = input(a['in']);
          out = sx <= 0 && sy <= 0
              ? src.copy()
              : gaussianBlur(src, math.max(0, sx), math.max(0, sy));
        case 'feOffset':
          final (dx, dy) = deviceOffset(
            double.tryParse(a['dx'] ?? '') ?? 0,
            double.tryParse(a['dy'] ?? '') ?? 0,
          );
          out = offset(input(a['in']), dx, dy);
        case 'feFlood':
          out = _fill(w, h, flood(p));
        case 'feColorMatrix':
          final values = svgNumbers(a['values'] ?? '');
          final src = input(a['in']);
          switch (a['type'] ?? 'matrix') {
            case 'saturate':
              out = colorMatrix(
                src,
                saturateMatrix(values.isEmpty ? 1 : values[0]),
              );
            case 'hueRotate':
              out = colorMatrix(
                src,
                hueRotateMatrix(values.isEmpty ? 0 : values[0]),
              );
            case 'luminanceToAlpha':
              out = colorMatrix(src, luminanceToAlphaMatrix);
            default:
              out = values.length == 20 ? colorMatrix(src, values) : src.copy();
          }
        case 'feComposite':
          final op = switch (a['operator']) {
            'in' => CompositeOperator.inside,
            'out' => CompositeOperator.out,
            'atop' => CompositeOperator.atop,
            'xor' => CompositeOperator.xor,
            'arithmetic' => CompositeOperator.arithmetic,
            _ => CompositeOperator.over,
          };
          double k(String n) => double.tryParse(a[n] ?? '') ?? 0;
          out = composite(
            input(a['in']),
            input(a['in2']),
            op,
            k1: k('k1'),
            k2: k('k2'),
            k3: k('k3'),
            k4: k('k4'),
          );
        case 'feMerge':
          final layers = [
            for (final node in p.children)
              if (node.tag == 'feMergeNode') input(node.attrs['in']),
          ];
          out = layers.isEmpty ? RasterImage(w, h) : merge(layers);
        case 'feBlend':
          out = blend(
            input(a['in']),
            input(a['in2']),
            svgBlendMode(a['mode']) ?? BlendMode.normal,
          );
        case 'feDropShadow':
          final std = svgNumbers(a['stdDeviation'] ?? '2');
          final (sx, sy) = deviceSize(
            std.isEmpty ? 2 : std[0],
            std.length > 1 ? std[1] : (std.isEmpty ? 2 : std[0]),
          );
          final (dx, dy) = deviceOffset(
            double.tryParse(a['dx'] ?? '') ?? 2,
            double.tryParse(a['dy'] ?? '') ?? 2,
          );
          out = dropShadow(input(a['in']), dx, dy, sx, sy, flood(p));
        case 'feComponentTransfer':
          out = _componentTransfer(input(a['in']), p);
        case 'feMorphology':
          final r = svgNumbers(a['radius'] ?? '0');
          final (mx, my) = deviceSize(
            r.isEmpty ? 0 : r[0],
            r.length > 1 ? r[1] : (r.isEmpty ? 0 : r[0]),
          );
          final src = input(a['in']);
          out = mx < 0 || my < 0 || (mx == 0 && my == 0)
              ? (mx == 0 && my == 0 ? src.copy() : RasterImage(w, h))
              : _morphology(
                  src,
                  mx.round(),
                  my.round(),
                  a['operator'] == 'dilate',
                );
        case 'feTile':
          final src = input(a['in']);
          final from = _sourceRect[src];
          out = from == null ? src.copy() : _tile(src, from);
        default:
          // Unsupported primitives (reported at parse time) pass their
          // input through.
          out = input(a['in']).copy();
      }
      final rect = subregion(p);
      _clipTo(out, rect);
      _sourceRect[out] = rect;
      final name = a['result']?.trim();
      if (name != null && name.isNotEmpty) results[name] = out;
      last = out;
    }
    final result = last ?? RasterImage(w, h);
    _clipTo(result, region);
    return linear ? _toSrgb(result) : result;
  };
}

/// The subregion each primitive result was clipped to (for feTile).
final _sourceRect = Expando<_Rect>();

RasterImage _fill(int w, int h, VectorColor c) => flood(w, h, c);

void _clipTo(RasterImage image, _Rect r) {
  final p = image.pixels;
  final w = image.width;
  for (var y = 0; y < image.height; y++) {
    final inside = y >= r.y0 && y < r.y1;
    for (var x = 0; x < w; x++) {
      if (inside && x >= r.x0 && x < r.x1) continue;
      final i = (y * w + x) * 4;
      p[i] = p[i + 1] = p[i + 2] = p[i + 3] = 0;
    }
  }
}

RasterImage _tile(RasterImage src, _Rect r) {
  final out = RasterImage(src.width, src.height);
  final tw = r.x1 - r.x0;
  final th = r.y1 - r.y0;
  if (tw <= 0 || th <= 0) return out;
  final s = src.pixels;
  final d = out.pixels;
  for (var y = 0; y < src.height; y++) {
    final sy = r.y0 + (y - r.y0) % th;
    if (sy < 0 || sy >= src.height) continue;
    for (var x = 0; x < src.width; x++) {
      final sx = r.x0 + (x - r.x0) % tw;
      if (sx < 0 || sx >= src.width) continue;
      final i = (y * src.width + x) * 4;
      final j = (sy * src.width + sx) * 4;
      d[i] = s[j];
      d[i + 1] = s[j + 1];
      d[i + 2] = s[j + 2];
      d[i + 3] = s[j + 3];
    }
  }
  return out;
}

RasterImage _morphology(RasterImage src, int rx, int ry, bool dilate) {
  final w = src.width;
  final h = src.height;
  RasterImage pass(RasterImage input, int r, bool horizontal) {
    if (r <= 0) return input.copy();
    final out = RasterImage(w, h);
    final s = input.pixels;
    final d = out.pixels;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final o = (y * w + x) * 4;
        for (var c = 0; c < 4; c++) {
          var v = dilate ? 0.0 : 1.0;
          for (var k = -r; k <= r; k++) {
            final xx = horizontal ? x + k : x;
            final yy = horizontal ? y : y + k;
            final double sample;
            if (xx < 0 || yy < 0 || xx >= w || yy >= h) {
              sample = 0;
            } else {
              sample = s[(yy * w + xx) * 4 + c];
            }
            v = dilate ? math.max(v, sample) : math.min(v, sample);
          }
          d[o + c] = v;
        }
      }
    }
    return out;
  }

  return pass(pass(src, rx, true), ry, false);
}

RasterImage _componentTransfer(RasterImage src, SvgNode node) {
  double Function(double)? func(String tag) {
    final f = node.children.where((c) => c.tag == tag).lastOrNull;
    if (f == null) return null;
    final a = f.attrs;
    final table = svgNumbers(a['tableValues'] ?? '');
    double n(String name, double fallback) =>
        double.tryParse(a[name] ?? '') ?? fallback;
    switch (a['type']) {
      case 'table':
        if (table.isEmpty) return null;
        final segs = table.length - 1;
        return (c) {
          if (segs == 0) return table[0];
          final k = math.min((c * segs).floor(), segs - 1);
          return table[k] + (c - k / segs) * segs * (table[k + 1] - table[k]);
        };
      case 'discrete':
        if (table.isEmpty) return null;
        return (c) =>
            table[math.min((c * table.length).floor(), table.length - 1)];
      case 'linear':
        final slope = n('slope', 1);
        final intercept = n('intercept', 0);
        return (c) => slope * c + intercept;
      case 'gamma':
        final amp = n('amplitude', 1);
        final exp = n('exponent', 1);
        final off = n('offset', 0);
        return (c) => amp * math.pow(c, exp).toDouble() + off;
    }
    return null;
  }

  final fs = [
    func('feFuncR'),
    func('feFuncG'),
    func('feFuncB'),
    func('feFuncA'),
  ];
  // Precompute lookup tables.
  const size = 1024;
  Float32List? lut(double Function(double)? f) {
    if (f == null) return null;
    return Float32List.fromList([
      for (var i = 0; i < size; i++) f(i / (size - 1)).clamp(0.0, 1.0),
    ]);
  }

  final luts = fs.map(lut).toList();
  final out = RasterImage(src.width, src.height);
  final s = src.pixels;
  final d = out.pixels;
  double apply(Float32List? lut, double v) =>
      lut == null ? v : lut[(v.clamp(0.0, 1.0) * (size - 1)).round()];
  for (var i = 0; i < s.length; i += 4) {
    final a = s[i + 3];
    final r = a > 0 ? s[i] / a : 0.0;
    final g = a > 0 ? s[i + 1] / a : 0.0;
    final b = a > 0 ? s[i + 2] / a : 0.0;
    final na = apply(luts[3], a);
    d[i] = apply(luts[0], r) * na;
    d[i + 1] = apply(luts[1], g) * na;
    d[i + 2] = apply(luts[2], b) * na;
    d[i + 3] = na;
  }
  return out;
}

// --- linearRGB ------------------------------------------------------------

final Float32List _toLinearLut = Float32List.fromList([
  for (var i = 0; i < 4096; i++) _srgbToLinear(i / 4095),
]);
final Float32List _toSrgbLut = Float32List.fromList([
  for (var i = 0; i < 4096; i++) _linearToSrgb(i / 4095),
]);

double _srgbToLinear(double c) =>
    c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

double _linearToSrgb(double c) => c <= 0.0031308
    ? c * 12.92
    : 1.055 * math.pow(c, 1 / 2.4).toDouble() - 0.055;

VectorColor _linearColor(VectorColor c) => VectorColor(
  _srgbToLinear(c.red),
  _srgbToLinear(c.green),
  _srgbToLinear(c.blue),
  c.alpha,
);

RasterImage _convert(RasterImage src, Float32List lut) {
  final out = RasterImage(src.width, src.height);
  final s = src.pixels;
  final d = out.pixels;
  for (var i = 0; i < s.length; i += 4) {
    final a = s[i + 3];
    if (a <= 0) continue;
    for (var c = 0; c < 3; c++) {
      final v = (s[i + c] / a).clamp(0.0, 1.0);
      d[i + c] = lut[(v * 4095).round()] * a;
    }
    d[i + 3] = a;
  }
  return out;
}

RasterImage _toLinear(RasterImage src) => _convert(src, _toLinearLut);

RasterImage _toSrgb(RasterImage src) => _convert(src, _toSrgbLut);
