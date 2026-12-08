// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/raster_blend.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/raster_filter.dart';

/// A 2D affine transform. Maps (x, y) to
/// (a * x + c * y + e, b * x + d * y + f), the SVG and PDF matrix layout.
@internal
@immutable
final class Affine {
  const Affine(this.a, this.b, this.c, this.d, this.e, this.f);

  const Affine.translation(double tx, double ty) : this(1, 0, 0, 1, tx, ty);

  const Affine.scaling(double sx, [double? sy])
    : this(sx, 0, 0, sy ?? sx, 0, 0);

  factory Affine.rotation(double radians) {
    final cos = math.cos(radians);
    final sin = math.sin(radians);
    return Affine(cos, sin, -sin, cos, 0, 0);
  }

  static const identity = Affine(1, 0, 0, 1, 0, 0);

  final double a;
  final double b;
  final double c;
  final double d;
  final double e;
  final double f;

  /// The transform that applies [other] first, then this
  /// (`this * other` in matrix terms). `canvas.concat(m)` sets the current
  /// transform to `current.multiply(m)`.
  Affine multiply(Affine other) => Affine(
    a * other.a + c * other.b,
    b * other.a + d * other.b,
    a * other.c + c * other.d,
    b * other.c + d * other.d,
    a * other.e + c * other.f + e,
    b * other.e + d * other.f + f,
  );

  /// Null when the transform is singular.
  Affine? invert() {
    final det = a * d - b * c;
    if (det == 0 || !det.isFinite) return null;
    return Affine(
      d / det,
      -b / det,
      -c / det,
      a / det,
      (c * f - d * e) / det,
      (b * e - a * f) / det,
    );
  }

  (double, double) apply(double x, double y) =>
      (a * x + c * y + e, b * x + d * y + f);
}

/// A path in user space: subpaths of lines and Béziers.
@internal
final class VectorPath {
  VectorPath();

  final List<RasterSubpath> _subpaths = [];
  RasterSubpath? _current;
  double _cx = 0;
  double _cy = 0;
  bool _hasPoint = false;

  RasterSubpath _ensureSubpath() {
    final current = _current;
    if (current != null && !current.closed) return current;
    // A segment after close() starts a new subpath at the closed one's start.
    final sub = RasterSubpath(_cx, _cy);
    _subpaths.add(sub);
    _current = sub;
    return sub;
  }

  void moveTo(double x, double y) {
    final sub = RasterSubpath(x, y);
    _subpaths.add(sub);
    _current = sub;
    _cx = x;
    _cy = y;
    _hasPoint = true;
  }

  void lineTo(double x, double y) {
    if (!_hasPoint) return moveTo(x, y);
    _ensureSubpath().coords
      ..add(_kLine)
      ..add(x)
      ..add(y);
    _cx = x;
    _cy = y;
  }

  void quadTo(double x1, double y1, double x, double y) {
    if (!_hasPoint) moveTo(x1, y1);
    _ensureSubpath().coords.addAll([_kQuad, x1, y1, x, y]);
    _cx = x;
    _cy = y;
  }

  void cubicTo(double x1, double y1, double x2, double y2, double x, double y) {
    if (!_hasPoint) moveTo(x1, y1);
    _ensureSubpath().coords.addAll([_kCubic, x1, y1, x2, y2, x, y]);
    _cx = x;
    _cy = y;
  }

  /// SVG elliptical arc (the `A` command) from the current point to (x, y),
  /// converted to cubics. Degenerate radii draw a line, as SVG specifies.
  void arcTo(
    double radiusX,
    double radiusY,
    double xAxisRotationDegrees,
    double x,
    double y, {
    required bool largeArc,
    required bool sweep,
  }) {
    if (!_hasPoint) moveTo(_cx, _cy);
    final x0 = _cx;
    final y0 = _cy;
    if (x0 == x && y0 == y) return;
    var rx = radiusX.abs();
    var ry = radiusY.abs();
    if (rx == 0 || ry == 0) return lineTo(x, y);
    final phi = xAxisRotationDegrees * math.pi / 180;
    final cosPhi = math.cos(phi);
    final sinPhi = math.sin(phi);
    final dx2 = (x0 - x) / 2;
    final dy2 = (y0 - y) / 2;
    final x1p = cosPhi * dx2 + sinPhi * dy2;
    final y1p = -sinPhi * dx2 + cosPhi * dy2;
    final lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry);
    if (lambda > 1) {
      final s = math.sqrt(lambda);
      rx *= s;
      ry *= s;
    }
    final rx2 = rx * rx;
    final ry2 = ry * ry;
    final num = rx2 * ry2 - rx2 * y1p * y1p - ry2 * x1p * x1p;
    final den = rx2 * y1p * y1p + ry2 * x1p * x1p;
    var coef = den == 0 ? 0.0 : math.sqrt(math.max(0, num / den));
    if (largeArc == sweep) coef = -coef;
    final cxp = coef * rx * y1p / ry;
    final cyp = -coef * ry * x1p / rx;
    final cx = cosPhi * cxp - sinPhi * cyp + (x0 + x) / 2;
    final cy = sinPhi * cxp + cosPhi * cyp + (y0 + y) / 2;
    double angle(double ux, double uy, double vx, double vy) {
      final a = math.atan2(ux * vy - uy * vx, ux * vx + uy * vy);
      return a;
    }

    final ux = (x1p - cxp) / rx;
    final uy = (y1p - cyp) / ry;
    final vx = (-x1p - cxp) / rx;
    final vy = (-y1p - cyp) / ry;
    final theta1 = angle(1, 0, ux, uy);
    var delta = angle(ux, uy, vx, vy);
    if (!sweep && delta > 0) delta -= 2 * math.pi;
    if (sweep && delta < 0) delta += 2 * math.pi;
    final segments = (delta.abs() / (math.pi / 2) - 1e-9).ceil().clamp(1, 8);
    final step = delta / segments;
    final k = 4 / 3 * math.tan(step / 4);
    var t = theta1;
    for (var i = 0; i < segments; i++) {
      final c1 = math.cos(t);
      final s1 = math.sin(t);
      final t2 = t + step;
      final c2 = math.cos(t2);
      final s2 = math.sin(t2);
      // Unit-circle control points, then scale, rotate and translate.
      (double, double) map(double px, double py) {
        final ex = px * rx;
        final ey = py * ry;
        return (cosPhi * ex - sinPhi * ey + cx, sinPhi * ex + cosPhi * ey + cy);
      }

      final p1 = map(c1 - k * s1, s1 + k * c1);
      final p2 = map(c2 + k * s2, s2 - k * c2);
      final p3 = i == segments - 1 ? (x, y) : map(c2, s2);
      cubicTo(p1.$1, p1.$2, p2.$1, p2.$2, p3.$1, p3.$2);
      t = t2;
    }
  }

  /// Closes the current subpath; the next segment starts at its first point.
  void close() {
    final current = _current;
    if (current == null || current.closed) return;
    current.closed = true;
    _cx = current.startX;
    _cy = current.startY;
  }

  void addRect(double x, double y, double width, double height) {
    moveTo(x, y);
    lineTo(x + width, y);
    lineTo(x + width, y + height);
    lineTo(x, y + height);
    close();
  }

  /// Rounded rectangle with radii clamped as SVG `<rect rx ry>` does.
  void addRoundRect(
    double x,
    double y,
    double width,
    double height,
    double radiusX,
    double radiusY,
  ) {
    final rx = math.min(radiusX.abs(), width.abs() / 2);
    final ry = math.min(radiusY.abs(), height.abs() / 2);
    if (rx == 0 || ry == 0) return addRect(x, y, width, height);
    const k = 1 - _kappa;
    final r = x + width;
    final b = y + height;
    moveTo(x + rx, y);
    lineTo(r - rx, y);
    cubicTo(r - rx * k, y, r, y + ry * k, r, y + ry);
    lineTo(r, b - ry);
    cubicTo(r, b - ry * k, r - rx * k, b, r - rx, b);
    lineTo(x + rx, b);
    cubicTo(x + rx * k, b, x, b - ry * k, x, b - ry);
    lineTo(x, y + ry);
    cubicTo(x, y + ry * k, x + rx * k, y, x + rx, y);
    close();
  }

  void addEllipse(double cx, double cy, double rx, double ry) {
    const k = _kappa;
    moveTo(cx + rx, cy);
    cubicTo(cx + rx, cy + ry * k, cx + rx * k, cy + ry, cx, cy + ry);
    cubicTo(cx - rx * k, cy + ry, cx - rx, cy + ry * k, cx - rx, cy);
    cubicTo(cx - rx, cy - ry * k, cx - rx * k, cy - ry, cx, cy - ry);
    cubicTo(cx + rx * k, cy - ry, cx + rx, cy - ry * k, cx + rx, cy);
    close();
  }

  /// Appends the subpaths of [other], mapped through [m] if given.
  void addPath(VectorPath other, [Affine? m]) {
    final src = m == null ? other : other.transformed(m);
    for (final sub in src._subpaths) {
      final copy = RasterSubpath(sub.startX, sub.startY)..closed = sub.closed;
      copy.coords.addAll(sub.coords);
      _subpaths.add(copy);
      _current = copy;
    }
    if (src._hasPoint) {
      _cx = src._cx;
      _cy = src._cy;
      _hasPoint = true;
    }
  }

  /// The current point, or null before the first moveTo.
  (double, double)? get currentPoint => _hasPoint ? (_cx, _cy) : null;

  bool get isEmpty => _subpaths.every((s) => s.coords.isEmpty);

  /// A copy with every point mapped through [m].
  VectorPath transformed(Affine m) {
    final out = VectorPath().._hasPoint = _hasPoint;
    final (cx, cy) = m.apply(_cx, _cy);
    out
      .._cx = cx
      .._cy = cy;
    for (final sub in _subpaths) {
      final (sx, sy) = m.apply(sub.startX, sub.startY);
      final copy = RasterSubpath(sx, sy)..closed = sub.closed;
      final c = sub.coords;
      var i = 0;
      while (i < c.length) {
        final kind = c[i];
        copy.coords.add(kind);
        final n = _pointCount(kind);
        for (var j = 0; j < n; j++) {
          final (px, py) = m.apply(c[i + 1 + j * 2], c[i + 2 + j * 2]);
          copy.coords
            ..add(px)
            ..add(py);
        }
        i += 1 + n * 2;
      }
      out._subpaths.add(copy);
      if (identical(sub, _current)) out._current = copy;
    }
    return out;
  }

  /// Flattens to polylines in the space of [m], within [tolerance] there.
  List<RasterPolyline> _flatten(Affine m, double tolerance) {
    final result = <RasterPolyline>[];
    for (final sub in _subpaths) {
      final pts = <double>[];
      var (x0, y0) = m.apply(sub.startX, sub.startY);
      pts
        ..add(x0)
        ..add(y0);
      final c = sub.coords;
      var i = 0;
      while (i < c.length) {
        final kind = c[i];
        if (kind == _kLine) {
          final (x, y) = m.apply(c[i + 1], c[i + 2]);
          pts
            ..add(x)
            ..add(y);
          x0 = x;
          y0 = y;
        } else if (kind == _kQuad) {
          final (x1, y1) = m.apply(c[i + 1], c[i + 2]);
          final (x2, y2) = m.apply(c[i + 3], c[i + 4]);
          final ddx = x0 - 2 * x1 + x2;
          final ddy = y0 - 2 * y1 + y2;
          final dd = math.sqrt(ddx * ddx + ddy * ddy);
          final n = _segmentCount(0.25 * dd, tolerance);
          for (var s = 1; s <= n; s++) {
            final t = s / n;
            final mt = 1 - t;
            pts
              ..add(mt * mt * x0 + 2 * mt * t * x1 + t * t * x2)
              ..add(mt * mt * y0 + 2 * mt * t * y1 + t * t * y2);
          }
          x0 = x2;
          y0 = y2;
        } else {
          final (x1, y1) = m.apply(c[i + 1], c[i + 2]);
          final (x2, y2) = m.apply(c[i + 3], c[i + 4]);
          final (x3, y3) = m.apply(c[i + 5], c[i + 6]);
          final ax = x0 - 2 * x1 + x2;
          final ay = y0 - 2 * y1 + y2;
          final bx = x1 - 2 * x2 + x3;
          final by = y1 - 2 * y2 + y3;
          final dd = math.sqrt(math.max(ax * ax + ay * ay, bx * bx + by * by));
          final n = _segmentCount(0.75 * dd, tolerance);
          for (var s = 1; s <= n; s++) {
            final t = s / n;
            final mt = 1 - t;
            final w0 = mt * mt * mt;
            final w1 = 3 * mt * mt * t;
            final w2 = 3 * mt * t * t;
            final w3 = t * t * t;
            pts
              ..add(w0 * x0 + w1 * x1 + w2 * x2 + w3 * x3)
              ..add(w0 * y0 + w1 * y1 + w2 * y2 + w3 * y3);
          }
          x0 = x3;
          y0 = y3;
        }
        i += 1 + _pointCount(kind) * 2;
      }
      result.add(RasterPolyline(pts, closed: sub.closed));
    }
    return result;
  }
}

const _kappa = 0.5522847498307936;
const double _kLine = 0;
const double _kQuad = 1;
const double _kCubic = 2;

int _pointCount(double kind) => kind == _kLine
    ? 1
    : kind == _kQuad
    ? 2
    : 3;

int _segmentCount(double error, double tolerance) {
  if (!error.isFinite || error <= tolerance) return 1;
  return math.sqrt(error / tolerance).ceil().clamp(1, 1000);
}

@internal
final class RasterSubpath {
  RasterSubpath(this.startX, this.startY);

  final double startX;
  final double startY;

  /// Flat list of `kind, x, y, ...` records.
  final List<double> coords = [];
  bool closed = false;
}

@internal
final class RasterPolyline {
  RasterPolyline(this.points, {required this.closed});

  /// Interleaved x, y.
  final List<double> points;
  final bool closed;
}

@internal
enum FillRule { nonZero, evenOdd }

@internal
enum StrokeCap { butt, round, square }

@internal
enum StrokeJoin { miter, round, bevel }

@internal
@immutable
final class StrokeStyle {
  const StrokeStyle({
    this.width = 1,
    this.cap = StrokeCap.butt,
    this.join = StrokeJoin.miter,
    this.miterLimit = 4,
    this.dashArray = const [],
    this.dashOffset = 0,
  });

  /// In user space; the stroke is built in user space and then transformed,
  /// so non-uniform scales give a non-uniform stroke as in SVG and PDF.
  final double width;
  final StrokeCap cap;
  final StrokeJoin join;
  final double miterLimit;

  /// Empty for a solid stroke. An odd count repeats, as SVG specifies.
  final List<double> dashArray;
  final double dashOffset;
}

/// Non-premultiplied sRGB color, components in 0..1.
@internal
@immutable
final class VectorColor {
  const VectorColor(this.red, this.green, this.blue, [this.alpha = 1]);

  static const black = VectorColor(0, 0, 0);
  static const transparent = VectorColor(0, 0, 0, 0);

  final double red;
  final double green;
  final double blue;
  final double alpha;

  VectorColor withAlpha(double value) => VectorColor(red, green, blue, value);
}

@internal
@immutable
final class GradientStop {
  const GradientStop(this.offset, this.color);

  /// 0..1, non-decreasing along the list.
  final double offset;
  final VectorColor color;
}

@internal
enum GradientSpread { pad, reflect, repeat }

/// How a gradient ramp blends between stops (always straight, not
/// premultiplied).
@internal
enum GradientInterpolation {
  /// Component-wise in sRGB, as SVG 1.1 and PDF specify.
  srgb,

  /// What actool's CoreSVG does: stops are converted to Generic RGB
  /// (gamma 1.8, Trinitron primaries, clipped to its gamut), blended there
  /// and converted back to sRGB. Fitted against actool renders to about one
  /// unit per channel. CoreGraphics PDF shadings blend in sRGB.
  coreSvg,
}

@internal
@immutable
sealed class VectorPaint {
  const VectorPaint();
}

@internal
final class SolidPaint extends VectorPaint {
  const SolidPaint(this.color);

  final VectorColor color;
}

/// Gradient geometry is in gradient space; [transform] maps it to the user
/// space of the shape being painted (SVG `gradientTransform` combined with
/// the `objectBoundingBox` mapping, or the PDF shading matrix).
@internal
final class LinearGradientPaint extends VectorPaint {
  const LinearGradientPaint({
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
    required this.stops,
    this.spread = GradientSpread.pad,
    this.transform = Affine.identity,
    this.extendStart = true,
    this.extendEnd = true,
    this.interpolation = GradientInterpolation.srgb,
  });

  final double x1;
  final double y1;
  final double x2;
  final double y2;
  final List<GradientStop> stops;
  final GradientSpread spread;
  final Affine transform;

  /// With [GradientSpread.pad], whether to paint before t = 0 / after
  /// t = 1 (PDF `Extend`). When false that side is left unpainted.
  final bool extendStart;
  final bool extendEnd;
  final GradientInterpolation interpolation;
}

/// Two-point conical gradient: focal circle (fx, fy, fr) to end circle
/// (cx, cy, r). SVG radial gradients and PDF type 3 shadings both map to it.
/// [extendStart]/[extendEnd] are used for PDF `Extend`; SVG uses [spread].
@internal
final class RadialGradientPaint extends VectorPaint {
  const RadialGradientPaint({
    required this.cx,
    required this.cy,
    required this.r,
    required this.stops,
    double? fx,
    double? fy,
    this.fr = 0,
    this.spread = GradientSpread.pad,
    this.transform = Affine.identity,
    this.extendStart = true,
    this.extendEnd = true,
    this.interpolation = GradientInterpolation.srgb,
  }) : fx = fx ?? cx,
       fy = fy ?? cy;

  final double cx;
  final double cy;
  final double r;
  final double fx;
  final double fy;
  final double fr;
  final List<GradientStop> stops;
  final GradientSpread spread;
  final Affine transform;

  /// With [GradientSpread.pad], whether to paint before t = 0 / after
  /// t = 1 (PDF `Extend`). When false that side is left unpainted.
  final bool extendStart;
  final bool extendEnd;
  final GradientInterpolation interpolation;
}

/// A tiling pattern. One cell spans 0..[width] x 0..[height] in pattern
/// space; [draw] paints it (in pattern space), [transform] maps pattern
/// space to the user space of the painted shape (SVG `patternTransform`,
/// PDF pattern `Matrix`). Cells repeat every [width] / [height] (PDF
/// XStep/YStep). The cell is rendered at device resolution.
@internal
final class PatternPaint extends VectorPaint {
  const PatternPaint({
    required this.width,
    required this.height,
    required this.draw,
    this.transform = Affine.identity,
  });

  final double width;
  final double height;
  final void Function(VectorCanvas canvas) draw;
  final Affine transform;
}

/// How [VectorCanvas.renderMask] turns content into coverage.
@internal
enum MaskType {
  /// Luminance of the premultiplied color (SVG `mask-type: luminance`,
  /// PDF `/S /Luminosity`).
  luminance,

  /// Alpha (SVG `mask-type: alpha`, PDF `/S /Alpha`).
  alpha,
}

/// Per-pixel coverage 0..1 of a canvas, from [VectorCanvas.renderMask].
@internal
final class VectorMask {
  VectorMask(this.coverage);

  /// `width * height` values.
  final Float32List coverage;
}

/// Immediate-mode rasterizer onto a transparent [width] x [height] pixel
/// surface. Paths are given in user space and mapped to pixels through the
/// current [transform]. Anti-aliased, source-over compositing.
@internal
final class VectorCanvas {
  VectorCanvas(this.width, this.height)
    : _surface = Float32List(width * height * 4);

  final int width;
  final int height;

  /// Premultiplied RGBA floats of the current layer.
  Float32List _surface;

  /// Coverage 0..1 per pixel, null for no clip.
  Float32List? _clip;

  /// User space to pixel space. Starts as identity.
  Affine transform = Affine.identity;
  final List<(Affine, Float32List?)> _saves = [];
  final List<RasterLayer> _layers = [];

  /// Sets the transform to `transform.multiply(m)`.
  void concat(Affine m) => transform = transform.multiply(m);

  /// Pushes transform and clip.
  void save() => _saves.add((transform, _clip));

  /// Pops what the matching [save] pushed.
  void restore() {
    if (_saves.isEmpty) return;
    final (t, c) = _saves.removeLast();
    transform = t;
    _clip = c;
  }

  /// Intersects the clip with [path] (user space, current transform).
  void clip(VectorPath path, {FillRule rule = FillRule.nonZero}) {
    final mask = Float32List(width * height);
    final cov = _rasterize(
      _deviceEdges(path._flatten(transform, _tolerance), closeAll: true),
      rule,
    );
    if (cov != null) {
      final w = cov.x1 - cov.x0;
      for (var y = cov.y0; y < cov.y1; y++) {
        final row = (y - cov.y0) * w;
        for (var x = cov.x0; x < cov.x1; x++) {
          mask[y * width + x] = cov.data[row + x - cov.x0];
        }
      }
    }
    final old = _clip;
    if (old != null) {
      for (var i = 0; i < mask.length; i++) {
        mask[i] *= old[i];
      }
    }
    _clip = mask;
  }

  /// Intersects the clip with [mask]; undone by [restore].
  void clipToMask(VectorMask mask) {
    final m = mask.coverage;
    final old = _clip;
    final out = Float32List(width * height);
    for (var i = 0; i < out.length; i++) {
      out[i] = old == null ? m[i] : m[i] * old[i];
    }
    _clip = out;
  }

  void fill(
    VectorPath path,
    VectorPaint paint, {
    FillRule rule = FillRule.nonZero,
    double opacity = 1,
    BlendMode blendMode = BlendMode.normal,
  }) {
    final cov = _rasterize(
      _deviceEdges(path._flatten(transform, _tolerance), closeAll: true),
      rule,
    );
    if (cov != null) _paint(cov, paint, opacity, blendMode);
  }

  void stroke(
    VectorPath path,
    StrokeStyle style,
    VectorPaint paint, {
    double opacity = 1,
    BlendMode blendMode = BlendMode.normal,
  }) {
    var alpha = opacity;
    var width = style.width;
    if (!(width > 0)) return;
    final m = transform;
    final scale = math.sqrt((m.a * m.d - m.b * m.c).abs());
    if (scale == 0 || !scale.isFinite) return;
    // Hairlines: keep at least ~1 device pixel, fading by the real width.
    final deviceWidth = width * scale;
    if (deviceWidth < 1) {
      alpha *= deviceWidth;
      width = 1 / scale;
    }
    final userTol = _tolerance / _maxScale(m);
    var lines = path._flatten(Affine.identity, userTol);
    if (style.dashArray.isNotEmpty) {
      lines = _dash(lines, style.dashArray, style.dashOffset);
    }
    final polys = <List<double>>[];
    RasterStroker(width / 2, style, userTol, polys).strokeAll(lines);
    final edges = <double>[];
    for (final poly in polys) {
      _addPolygon(edges, poly, m);
    }
    final cov = _rasterize(edges, FillRule.nonZero);
    if (cov != null) _paint(cov, paint, alpha, blendMode);
  }

  /// Starts an offscreen layer; drawing goes there until [endLayer], which
  /// composites it with [opacity] (group opacity: SVG `opacity` on a group,
  /// PDF transparency groups). Layers nest. Also does [save]/[restore].
  ///
  /// At [endLayer] the content goes through [filter] (if any), is
  /// multiplied by [mask] and [opacity], then composited with [blendMode].
  void beginLayer({
    double opacity = 1,
    BlendMode blendMode = BlendMode.normal,
    VectorMask? mask,
    LayerFilter? filter,
  }) {
    save();
    _layers.add(
      RasterLayer(_surface, opacity, _saves.length, blendMode, mask, filter),
    );
    _surface = Float32List(width * height * 4);
  }

  void endLayer() {
    if (_layers.isEmpty) return;
    var layer = _surface;
    final info = _layers.removeLast();
    final parent = _surface = info.parent;
    final filter = info.filter;
    if (filter != null) {
      final result = filter(RasterImage(width, height, layer));
      if (result.width == width && result.height == height) {
        layer = result.pixels;
      }
    }
    final o = info.opacity.clamp(0.0, 1.0);
    final mask = info.mask?.coverage;
    final mode = info.blendMode;
    if (o > 0) {
      for (var i = 0; i < layer.length; i += 4) {
        var k = o;
        if (mask != null) k *= mask[i >> 2];
        final sa = layer[i + 3] * k;
        if (sa <= 0) continue;
        blendPixel(
          parent,
          i,
          layer[i] * k,
          layer[i + 1] * k,
          layer[i + 2] * k,
          sa,
          mode,
        );
      }
    }
    while (_saves.length > info.depth) {
      _saves.removeLast();
    }
    restore();
  }

  /// Renders [draw] (on this canvas, starting from the current transform
  /// and no clip; both are restored afterwards) into a scratch surface and
  /// converts it to a mask. [backdrop] (PDF `/BC`) is an opaque color
  /// under the content for [MaskType.luminance]; default black.
  VectorMask renderMask(
    void Function() draw, {
    MaskType type = MaskType.luminance,
    VectorColor? backdrop,
  }) {
    final saved = _surface;
    final layers = _layers.length;
    _surface = Float32List(width * height * 4);
    if (backdrop != null && type == MaskType.luminance) {
      final s = _surface;
      for (var i = 0; i < s.length; i += 4) {
        s[i] = backdrop.red;
        s[i + 1] = backdrop.green;
        s[i + 2] = backdrop.blue;
        s[i + 3] = 1;
      }
    }
    save();
    _clip = null;
    final depth = _saves.length;
    try {
      draw();
    } finally {
      while (_layers.length > layers) {
        endLayer();
      }
      while (_saves.length > depth) {
        _saves.removeLast();
      }
      restore();
    }
    final s = _surface;
    _surface = saved;
    final out = Float32List(width * height);
    for (var i = 0; i < out.length; i++) {
      final o = i * 4;
      final v = type == MaskType.alpha
          ? s[o + 3]
          : 0.2125 * s[o] + 0.7154 * s[o + 1] + 0.0721 * s[o + 2];
      out[i] = v.clamp(0.0, 1.0);
    }
    return VectorMask(out);
  }

  /// Draws a [pixelWidth] x [pixelHeight] image of non-premultiplied RGBA
  /// bytes. [imageToUser] maps image pixel space (0..pixelWidth,
  /// 0..pixelHeight, y down) to user space; the current transform applies on
  /// top. Bilinear sampling.
  void drawImage(
    int pixelWidth,
    int pixelHeight,
    Uint8List rgba,
    Affine imageToUser, {
    double opacity = 1,
    BlendMode blendMode = BlendMode.normal,
  }) {
    if (pixelWidth <= 0 || pixelHeight <= 0) return;
    final m = transform.multiply(imageToUser);
    final inv = m.invert();
    if (inv == null) return;
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (final (u, v) in [
      (0.0, 0.0),
      (pixelWidth.toDouble(), 0.0),
      (0.0, pixelHeight.toDouble()),
      (pixelWidth.toDouble(), pixelHeight.toDouble()),
    ]) {
      final (x, y) = m.apply(u, v);
      minX = math.min(minX, x);
      minY = math.min(minY, y);
      maxX = math.max(maxX, x);
      maxY = math.max(maxY, y);
    }
    final x0 = math.max(0, minX.floor() - 1);
    final y0 = math.max(0, minY.floor() - 1);
    final x1 = math.min(width, maxX.ceil() + 1);
    final y1 = math.min(height, maxY.ceil() + 1);
    if (x0 >= x1 || y0 >= y1) return;
    // Premultiplied float copy of the source.
    final src = Float32List(pixelWidth * pixelHeight * 4);
    for (var i = 0; i < src.length; i += 4) {
      final a = rgba[i + 3] / 255;
      src[i] = rgba[i] / 255 * a;
      src[i + 1] = rgba[i + 1] / 255 * a;
      src[i + 2] = rgba[i + 2] / 255 * a;
      src[i + 3] = a;
    }
    final clip = _clip;
    final s = _surface;
    final op = opacity.clamp(0.0, 1.0);
    // Device pixels per image pixel along u and v.
    final du = 1 / math.max(1e-12, math.sqrt(inv.a * inv.a + inv.c * inv.c));
    final dv = 1 / math.max(1e-12, math.sqrt(inv.b * inv.b + inv.d * inv.d));
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        final p = y * width + x;
        var k = op;
        if (clip != null) k *= clip[p];
        if (k <= 0) continue;
        final px = x + 0.5;
        final py = y + 0.5;
        final uc = inv.a * px + inv.c * py + inv.e;
        final vc = inv.b * px + inv.d * py + inv.f;
        // Anti-aliased image edges: device distance to the image border.
        final eu = math.min(uc, pixelWidth - uc) * du + 0.5;
        final ev = math.min(vc, pixelHeight - vc) * dv + 0.5;
        if (eu <= 0 || ev <= 0) continue;
        if (eu < 1) k *= eu;
        if (ev < 1) k *= ev;
        final u = (uc - 0.5).clamp(0.0, pixelWidth - 1.0);
        final v = (vc - 0.5).clamp(0.0, pixelHeight - 1.0);
        final iu = u.floor();
        final iv = v.floor();
        final fu = u - iu;
        final fv = v - iv;
        var r = 0.0;
        var g = 0.0;
        var b = 0.0;
        var a = 0.0;
        for (var j = 0; j < 4; j++) {
          final sx = iu + (j & 1);
          final sy = iv + (j >> 1);
          if (sx < 0 || sy < 0 || sx >= pixelWidth || sy >= pixelHeight) {
            continue;
          }
          final w =
              ((j & 1) == 1 ? fu : 1 - fu) * ((j >> 1) == 1 ? fv : 1 - fv);
          final q = (sy * pixelWidth + sx) * 4;
          r += src[q] * w;
          g += src[q + 1] * w;
          b += src[q + 2] * w;
          a += src[q + 3] * w;
        }
        final sa = a * k;
        if (sa <= 0) continue;
        blendPixel(s, p * 4, r * k, g * k, b * k, sa, blendMode);
      }
    }
  }

  /// The surface as premultiplied BGRA.
  BitmapSource toBitmap() {
    final s = _surface;
    final out = Uint8List(width * height * 4);
    var opaque = true;
    for (var i = 0; i < s.length; i += 4) {
      final a = _byte(s[i + 3]);
      if (a != 255) opaque = false;
      out[i] = math.min(a, _byte(s[i + 2]));
      out[i + 1] = math.min(a, _byte(s[i + 1]));
      out[i + 2] = math.min(a, _byte(s[i]));
      out[i + 3] = a;
    }
    return BitmapSource(
      width: width,
      height: height,
      opaque: opaque,
      bgra: out,
    );
  }

  static int _byte(double v) {
    if (!(v > 0)) return 0;
    if (v >= 1) return 255;
    return (v * 255 + 0.5).toInt();
  }

  static const _tolerance = 0.01;

  static double _maxScale(Affine m) {
    final sx = math.sqrt(m.a * m.a + m.b * m.b);
    final sy = math.sqrt(m.c * m.c + m.d * m.d);
    final s = math.max(sx, sy);
    return s > 0 && s.isFinite ? s : 1;
  }

  /// Edges as `x0, y0, x1, y1` quadruples in device space.
  static List<double> _deviceEdges(
    List<RasterPolyline> lines, {
    required bool closeAll,
  }) {
    final edges = <double>[];
    for (final line in lines) {
      final p = line.points;
      final n = p.length ~/ 2;
      if (n < 2) continue;
      for (var i = 0; i < n - 1; i++) {
        edges.addAll([p[i * 2], p[i * 2 + 1], p[i * 2 + 2], p[i * 2 + 3]]);
      }
      if (closeAll) {
        edges.addAll([p[n * 2 - 2], p[n * 2 - 1], p[0], p[1]]);
      }
    }
    return edges;
  }

  static void _addPolygon(List<double> edges, List<double> poly, Affine m) {
    final n = poly.length ~/ 2;
    if (n < 3) return;
    var (px, py) = m.apply(poly[n * 2 - 2], poly[n * 2 - 1]);
    for (var i = 0; i < n; i++) {
      final (x, y) = m.apply(poly[i * 2], poly[i * 2 + 1]);
      edges.addAll([px, py, x, y]);
      px = x;
      py = y;
    }
  }

  static const _subSamples = 16;

  /// Scanline coverage: [_subSamples] sub-scanlines per pixel row with
  /// winding counts, exact horizontal span coverage.
  RasterCoverage? _rasterize(List<double> edges, FillRule rule) {
    final count = edges.length ~/ 4;
    if (count == 0) return null;
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    // Normalized edges: top y, bottom y, x at top, dx/dy, direction.
    final ey0 = Float64List(count);
    final ey1 = Float64List(count);
    final ex = Float64List(count);
    final eslope = Float64List(count);
    final edir = Int8List(count);
    var n = 0;
    for (var i = 0; i < count; i++) {
      var x0 = edges[i * 4];
      var y0 = edges[i * 4 + 1];
      var x1 = edges[i * 4 + 2];
      var y1 = edges[i * 4 + 3];
      if (!(x0.isFinite && y0.isFinite && x1.isFinite && y1.isFinite)) {
        continue;
      }
      minX = math.min(minX, math.min(x0, x1));
      maxX = math.max(maxX, math.max(x0, x1));
      if (y0 == y1) continue;
      var dir = 1;
      if (y0 > y1) {
        dir = -1;
        var t = x0;
        x0 = x1;
        x1 = t;
        t = y0;
        y0 = y1;
        y1 = t;
      }
      minY = math.min(minY, y0);
      maxY = math.max(maxY, y1);
      ey0[n] = y0;
      ey1[n] = y1;
      eslope[n] = (x1 - x0) / (y1 - y0);
      ex[n] = x0;
      edir[n] = dir;
      n++;
    }
    if (n == 0) return null;
    final bx0 = math.max(0, minX.floor());
    final by0 = math.max(0, minY.floor());
    final bx1 = math.min(width, maxX.ceil() + 1);
    final by1 = math.min(height, maxY.ceil() + 1);
    if (bx0 >= bx1 || by0 >= by1) return null;
    final w = bx1 - bx0;
    final data = Float32List(w * (by1 - by0));
    final order = List<int>.generate(n, (i) => i)
      ..sort((a, b) => ey0[a].compareTo(ey0[b]));
    final active = <int>[];
    var next = 0;
    final xs = Float64List(n);
    final ws = Int8List(n);
    final idx = List<int>.filled(n, 0);
    const weight = 1 / _subSamples;
    final evenOdd = rule == FillRule.evenOdd;
    for (var y = by0; y < by1; y++) {
      final rowBase = (y - by0) * w;
      for (var s = 0; s < _subSamples; s++) {
        final sy = y + (s + 0.5) * weight;
        while (next < n && ey0[order[next]] <= sy) {
          active.add(order[next++]);
        }
        active.removeWhere((e) => ey1[e] <= sy);
        var k = 0;
        for (final e in active) {
          if (ey0[e] > sy) continue;
          idx[k] = k;
          xs[k] = ex[e] + (sy - ey0[e]) * eslope[e];
          ws[k] = edir[e];
          k++;
        }
        if (k < 2) continue;
        final sorted = idx.sublist(0, k)
          ..sort((a, b) => xs[a].compareTo(xs[b]));
        var winding = 0;
        for (var j = 0; j < k - 1; j++) {
          winding += ws[sorted[j]];
          final inside = evenOdd ? winding.isOdd : winding != 0;
          if (!inside) continue;
          var xa = xs[sorted[j]] - bx0;
          var xb = xs[sorted[j + 1]] - bx0;
          if (xa < 0) xa = 0;
          if (xb > w) xb = w.toDouble();
          if (xb <= xa) continue;
          final ia = xa.floor();
          final ib = xb.floor();
          if (ia == ib) {
            data[rowBase + ia] += (xb - xa) * weight;
          } else {
            data[rowBase + ia] += (ia + 1 - xa) * weight;
            for (var i = ia + 1; i < ib; i++) {
              data[rowBase + i] += weight;
            }
            if (ib < w) data[rowBase + ib] += (xb - ib) * weight;
          }
        }
      }
    }
    return RasterCoverage(bx0, by0, bx1, by1, data);
  }

  void _paint(
    RasterCoverage cov,
    VectorPaint paint,
    double opacity,
    BlendMode mode,
  ) {
    final op = opacity.clamp(0.0, 1.0);
    if (op <= 0) return;
    final shader = RasterShader.create(paint, transform);
    if (shader == null) return;
    final clip = _clip;
    final s = _surface;
    final w = cov.x1 - cov.x0;
    final color = Float64List(4);
    for (var y = cov.y0; y < cov.y1; y++) {
      final row = (y - cov.y0) * w;
      for (var x = cov.x0; x < cov.x1; x++) {
        var c = cov.data[row + x - cov.x0];
        if (c <= 0) continue;
        if (c > 1) c = 1;
        final p = y * width + x;
        if (clip != null) {
          c *= clip[p];
          if (c <= 0) continue;
        }
        c *= op;
        shader.shade(x + 0.5, y + 0.5, color);
        final sa = color[3] * c;
        if (sa <= 0) continue;
        final o = p * 4;
        if (mode != BlendMode.normal) {
          blendPixel(s, o, color[0] * c, color[1] * c, color[2] * c, sa, mode);
          continue;
        }
        final inv = 1 - sa;
        s[o] = color[0] * c + s[o] * inv;
        s[o + 1] = color[1] * c + s[o + 1] * inv;
        s[o + 2] = color[2] * c + s[o + 2] * inv;
        s[o + 3] = sa + s[o + 3] * inv;
      }
    }
  }
}

@internal
final class RasterCoverage {
  RasterCoverage(this.x0, this.y0, this.x1, this.y1, this.data);

  final int x0;
  final int y0;
  final int x1;
  final int y1;
  final Float32List data;
}

/// Produces premultiplied RGBA for device pixel centers.
@internal
abstract class RasterShader {
  static RasterShader? create(VectorPaint paint, Affine ctm) {
    switch (paint) {
      case SolidPaint(:final color):
        if (color.alpha <= 0) return null;
        return RasterSolidShader(color);
      case LinearGradientPaint():
        final inv = ctm.multiply(paint.transform).invert();
        if (inv == null) return null;
        return RasterLinearShader(paint, inv);
      case RadialGradientPaint():
        final inv = ctm.multiply(paint.transform).invert();
        if (inv == null) return null;
        return RasterRadialShader(paint, inv);
      case PatternPaint():
        return RasterPatternShader.create(paint, ctm);
    }
  }

  void shade(double x, double y, Float64List out);
}

@internal
final class RasterSolidShader implements RasterShader {
  RasterSolidShader(VectorColor c) {
    final a = c.alpha.clamp(0.0, 1.0);
    _r = c.red.clamp(0.0, 1.0) * a;
    _g = c.green.clamp(0.0, 1.0) * a;
    _b = c.blue.clamp(0.0, 1.0) * a;
    _a = a;
  }

  late final double _r;
  late final double _g;
  late final double _b;
  late final double _a;

  @override
  void shade(double x, double y, Float64List out) {
    out[0] = _r;
    out[1] = _g;
    out[2] = _b;
    out[3] = _a;
  }
}

/// Premultiplied color lookup over t in 0..1 plus pad/reflect/repeat.
@internal
final class RasterRamp {
  RasterRamp(
    List<GradientStop> source,
    this.spread, {
    required this.extendStart,
    required this.extendEnd,
    GradientInterpolation interpolation = GradientInterpolation.srgb,
  }) : lut = Float64List(_size * 4) {
    if (source.isEmpty) {
      empty = true;
      return;
    }
    final coreSvg = interpolation == GradientInterpolation.coreSvg;
    final stops = coreSvg
        ? [
            for (final s in source)
              GradientStop(s.offset, _srgbToGeneric(s.color)),
          ]
        : source;
    var j = 0;
    for (var i = 0; i < _size; i++) {
      final t = i / (_size - 1);
      while (j < stops.length - 1 && stops[j + 1].offset < t) {
        j++;
      }
      final VectorColor mixed;
      final a = stops[j];
      if (t <= a.offset || j == stops.length - 1) {
        mixed = a.color;
      } else {
        final b = stops[j + 1];
        final span = b.offset - a.offset;
        final f = span <= 0 ? 1.0 : (t - a.offset) / span;
        mixed = VectorColor(
          a.color.red + (b.color.red - a.color.red) * f,
          a.color.green + (b.color.green - a.color.green) * f,
          a.color.blue + (b.color.blue - a.color.blue) * f,
          a.color.alpha + (b.color.alpha - a.color.alpha) * f,
        );
      }
      final VectorColor c = coreSvg ? _genericToSrgb(mixed) : mixed;
      final alpha = c.alpha.clamp(0.0, 1.0);
      lut[i * 4] = c.red.clamp(0.0, 1.0) * alpha;
      lut[i * 4 + 1] = c.green.clamp(0.0, 1.0) * alpha;
      lut[i * 4 + 2] = c.blue.clamp(0.0, 1.0) * alpha;
      lut[i * 4 + 3] = alpha;
    }
  }

  static const _size = 1024;

  // Generic RGB Profile.icc: gamma 1.80078125; linear Generic RGB to linear
  // sRGB via the D50 profile colorants (sRGB Profile.icc inverse times
  // Generic RGB colorants).
  static const _genericGamma = 1.80078125;
  static const _toSrgb = [
    1.025252, -0.026562, 0.001301, //
    0.019408, 0.948043, 0.032593, //
    -0.001763, -0.001436, 1.003215,
  ];
  static final _toGeneric = _invert3(_toSrgb);

  static VectorColor _srgbToGeneric(VectorColor c) {
    final l = [_srgbDecode(c.red), _srgbDecode(c.green), _srgbDecode(c.blue)];
    double ch(int r) => math
        .pow(
          (_toGeneric[r * 3] * l[0] +
                  _toGeneric[r * 3 + 1] * l[1] +
                  _toGeneric[r * 3 + 2] * l[2])
              .clamp(0.0, 1.0),
          1 / _genericGamma,
        )
        .toDouble();
    return VectorColor(ch(0), ch(1), ch(2), c.alpha);
  }

  static VectorColor _genericToSrgb(VectorColor c) {
    final l = [
      for (final v in [c.red, c.green, c.blue])
        math.pow(v.clamp(0.0, 1.0), _genericGamma).toDouble(),
    ];
    double ch(int r) => _srgbEncode(
      _toSrgb[r * 3] * l[0] +
          _toSrgb[r * 3 + 1] * l[1] +
          _toSrgb[r * 3 + 2] * l[2],
    );
    return VectorColor(ch(0), ch(1), ch(2), c.alpha);
  }

  static double _srgbDecode(double v) =>
      v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();

  static double _srgbEncode(double l) {
    final v = l.clamp(0.0, 1.0);
    return v <= 0.0031308 ? 12.92 * v : 1.055 * math.pow(v, 1 / 2.4) - 0.055;
  }

  static List<double> _invert3(List<double> m) {
    final [a, b, c, d, e, f, g, h, i] = m;
    final det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g);
    return [
      (e * i - f * h) / det,
      (c * h - b * i) / det,
      (b * f - c * e) / det,
      (f * g - d * i) / det,
      (a * i - c * g) / det,
      (c * d - a * f) / det,
      (d * h - e * g) / det,
      (b * g - a * h) / det,
      (a * e - b * d) / det,
    ];
  }

  final Float64List lut;
  final GradientSpread spread;
  final bool extendStart;
  final bool extendEnd;
  bool empty = false;

  void write(double value, Float64List out) {
    var t = value;
    if (empty || t.isNaN) {
      out.fillRange(0, 4, 0);
      return;
    }
    switch (spread) {
      case GradientSpread.pad:
        if (t < 0) {
          if (!extendStart) return out.fillRange(0, 4, 0);
          t = 0;
        } else if (t > 1) {
          if (!extendEnd) return out.fillRange(0, 4, 0);
          t = 1;
        }
      case GradientSpread.repeat:
        t -= t.floorToDouble();
      case GradientSpread.reflect:
        t = t.abs() % 2;
        if (t > 1) t = 2 - t;
    }
    final i = (t * (_size - 1) + 0.5).toInt() * 4;
    out[0] = lut[i];
    out[1] = lut[i + 1];
    out[2] = lut[i + 2];
    out[3] = lut[i + 3];
  }

  /// The last stop color, for degenerate gradients.
  void writeLast(Float64List out) {
    if (empty) return out.fillRange(0, 4, 0);
    const i = (_size - 1) * 4;
    out.setRange(0, 4, lut, i);
  }
}

@internal
final class RasterLinearShader implements RasterShader {
  RasterLinearShader(LinearGradientPaint p, this.inv)
    : ramp = RasterRamp(
        p.stops,
        p.spread,
        extendStart: p.extendStart,
        extendEnd: p.extendEnd,
        interpolation: p.interpolation,
      ),
      x1 = p.x1,
      y1 = p.y1,
      dx = p.x2 - p.x1,
      dy = p.y2 - p.y1;

  final Affine inv;
  final RasterRamp ramp;
  final double x1;
  final double y1;
  final double dx;
  final double dy;

  @override
  void shade(double x, double y, Float64List out) {
    final len2 = dx * dx + dy * dy;
    if (len2 == 0) return ramp.writeLast(out);
    final gx = inv.a * x + inv.c * y + inv.e;
    final gy = inv.b * x + inv.d * y + inv.f;
    ramp.write(((gx - x1) * dx + (gy - y1) * dy) / len2, out);
  }
}

@internal
final class RasterRadialShader implements RasterShader {
  RasterRadialShader(RadialGradientPaint p, this.inv)
    : ramp = RasterRamp(
        p.stops,
        p.spread,
        extendStart: p.extendStart,
        extendEnd: p.extendEnd,
        interpolation: p.interpolation,
      ),
      fx = p.fx,
      fy = p.fy,
      fr = p.fr,
      cdx = p.cx - p.fx,
      cdy = p.cy - p.fy,
      dr = p.r - p.fr,
      degenerate = p.r <= 0 || (p.r == p.fr && p.cx == p.fx && p.cy == p.fy);

  final Affine inv;
  final RasterRamp ramp;
  final double fx;
  final double fy;
  final double fr;
  final double cdx;
  final double cdy;
  final double dr;
  final bool degenerate;

  @override
  void shade(double x, double y, Float64List out) {
    if (degenerate) return ramp.writeLast(out);
    final px = inv.a * x + inv.c * y + inv.e - fx;
    final py = inv.b * x + inv.d * y + inv.f - fy;
    // |p - t*cd| = fr + t*dr, the largest t with a non-negative radius.
    final a = cdx * cdx + cdy * cdy - dr * dr;
    final b = px * cdx + py * cdy + fr * dr;
    final c = px * px + py * py - fr * fr;
    double t;
    if (a.abs() < 1e-12) {
      if (b == 0) return out.fillRange(0, 4, 0);
      t = c / (2 * b);
      if (fr + t * dr < 0) return out.fillRange(0, 4, 0);
    } else {
      final disc = b * b - a * c;
      if (disc < 0) return out.fillRange(0, 4, 0);
      final sq = math.sqrt(disc);
      final t1 = (b + sq) / a;
      final t2 = (b - sq) / a;
      final hi = math.max(t1, t2);
      final lo = math.min(t1, t2);
      if (fr + hi * dr >= 0) {
        t = hi;
      } else if (fr + lo * dr >= 0) {
        t = lo;
      } else {
        return out.fillRange(0, 4, 0);
      }
    }
    ramp.write(t, out);
  }
}

const _maxDashes = 100000;

/// Splits polylines by a dash pattern (in user units).
List<RasterPolyline> _dash(
  List<RasterPolyline> lines,
  List<double> pattern,
  double offset,
) {
  final dashes = pattern.length.isOdd ? [...pattern, ...pattern] : pattern;
  if (dashes.any((d) => d < 0 || !d.isFinite)) return lines;
  final total = dashes.fold<double>(0, (a, b) => a + b);
  if (total <= 0) return lines;
  // Patterns far finer than the path (0.000001 on a long line) would take
  // forever and draw a solid line anyway.
  var length = 0.0;
  for (final line in lines) {
    final p = line.points;
    for (var i = 2; i + 1 < p.length; i += 2) {
      final dx = p[i] - p[i - 2];
      final dy = p[i + 1] - p[i - 1];
      length += math.sqrt(dx * dx + dy * dy);
    }
  }
  if (!(length / total * dashes.length <= _maxDashes)) return lines;
  final out = <RasterPolyline>[];
  for (final line in lines) {
    final p = [...line.points];
    if (line.closed && p.length >= 4) p.addAll([p[0], p[1]]);
    // Phase at the start of each subpath.
    var phase = offset % total;
    if (phase < 0) phase += total;
    var di = 0;
    while (phase >= dashes[di]) {
      phase -= dashes[di];
      di = (di + 1) % dashes.length;
    }
    var remaining = dashes[di] - phase;
    var on = di.isEven;
    var current = on ? <double>[p[0], p[1]] : null;
    for (var i = 2; i + 1 < p.length; i += 2) {
      var x0 = p[i - 2];
      var y0 = p[i - 1];
      final x1 = p[i];
      final y1 = p[i + 1];
      var segLen = math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
      while (segLen > remaining) {
        final f = remaining / segLen;
        final mx = x0 + (x1 - x0) * f;
        final my = y0 + (y1 - y0) * f;
        if (on) {
          current!.addAll([mx, my]);
          out.add(RasterPolyline(current, closed: false));
          current = null;
        } else {
          current = [mx, my];
        }
        on = !on;
        segLen -= remaining;
        x0 = mx;
        y0 = my;
        di = (di + 1) % dashes.length;
        remaining = dashes[di];
      }
      remaining -= segLen;
      if (on) current!.addAll([x1, y1]);
    }
    if (on && current != null && current.length >= 4) {
      out.add(RasterPolyline(current, closed: false));
    }
  }
  return out;
}

/// Builds stroke outlines as positively oriented polygons whose nonzero
/// union is the stroke.
@internal
final class RasterStroker {
  RasterStroker(this.hw, this.style, this.tol, this.out);

  final double hw;
  final StrokeStyle style;
  final double tol;
  final List<List<double>> out;

  void strokeAll(List<RasterPolyline> lines) {
    for (final line in lines) {
      _stroke(line);
    }
  }

  void _emit(List<double> poly) {
    var area = 0.0;
    final n = poly.length ~/ 2;
    if (n < 3) return;
    for (var i = 0; i < n; i++) {
      final j = (i + 1) % n;
      area += poly[i * 2] * poly[j * 2 + 1] - poly[j * 2] * poly[i * 2 + 1];
    }
    if (area == 0) return;
    if (area < 0) {
      final rev = <double>[];
      for (var i = n - 1; i >= 0; i--) {
        rev.addAll([poly[i * 2], poly[i * 2 + 1]]);
      }
      out.add(rev);
    } else {
      out.add(poly);
    }
  }

  void _circle(double cx, double cy) {
    final steps = math
        .max(8, (math.pi / math.acos(math.max(-1, 1 - tol / hw))).ceil())
        .clamp(8, 512);
    final poly = <double>[];
    for (var i = 0; i < steps; i++) {
      final a = 2 * math.pi * i / steps;
      poly.addAll([cx + hw * math.cos(a), cy + hw * math.sin(a)]);
    }
    _emit(poly);
  }

  void _stroke(RasterPolyline line) {
    // Drop consecutive duplicates.
    final src = line.points;
    final p = <double>[];
    for (var i = 0; i + 1 < src.length; i += 2) {
      final n = p.length;
      if (n >= 2 && p[n - 2] == src[i] && p[n - 1] == src[i + 1]) continue;
      p.addAll([src[i], src[i + 1]]);
    }
    var closed = line.closed;
    var n = p.length ~/ 2;
    if (closed && n > 1 && p[0] == p[n * 2 - 2] && p[1] == p[n * 2 - 1]) {
      p.length -= 2;
      n--;
    }
    if (n == 0) return;
    if (n == 1) {
      // Zero-length subpath: a dot for round/square caps.
      switch (style.cap) {
        case StrokeCap.round:
          _circle(p[0], p[1]);
        case StrokeCap.square:
          _emit([
            p[0] - hw, p[1] - hw, p[0] + hw, p[1] - hw, //
            p[0] + hw, p[1] + hw, p[0] - hw, p[1] + hw,
          ]);
        case StrokeCap.butt:
      }
      return;
    }
    if (n == 2) closed = false;
    final segs = closed ? n : n - 1;
    for (var i = 0; i < segs; i++) {
      final j = (i + 1) % n;
      final x0 = p[i * 2];
      final y0 = p[i * 2 + 1];
      final x1 = p[j * 2];
      final y1 = p[j * 2 + 1];
      final (nx, ny) = _normal(x0, y0, x1, y1);
      _emit([
        x0 + nx, y0 + ny, x1 + nx, y1 + ny, //
        x1 - nx, y1 - ny, x0 - nx, y0 - ny,
      ]);
    }
    // Joins.
    final first = closed ? 0 : 1;
    final last = closed ? n : n - 1;
    for (var i = first; i < last; i++) {
      final prev = (i - 1 + n) % n;
      final next = (i + 1) % n;
      _join(
        p[prev * 2],
        p[prev * 2 + 1],
        p[i * 2],
        p[i * 2 + 1],
        p[next * 2],
        p[next * 2 + 1],
      );
    }
    if (!closed) {
      _cap(p[2], p[3], p[0], p[1]);
      _cap(p[n * 2 - 4], p[n * 2 - 3], p[n * 2 - 2], p[n * 2 - 1]);
    }
  }

  (double, double) _normal(double x0, double y0, double x1, double y1) {
    final dx = x1 - x0;
    final dy = y1 - y0;
    final len = math.sqrt(dx * dx + dy * dy);
    return (-dy / len * hw, dx / len * hw);
  }

  /// Cap at (x, y), the end of the segment coming from (fx, fy).
  void _cap(double fx, double fy, double x, double y) {
    switch (style.cap) {
      case StrokeCap.butt:
        return;
      case StrokeCap.round:
        return _circle(x, y);
      case StrokeCap.square:
        final (nx, ny) = _normal(fx, fy, x, y);
        // Direction scaled to hw is (ny, -nx).
        final ex = x + ny;
        final ey = y - nx;
        _emit([
          x + nx, y + ny, ex + nx, ey + ny, //
          ex - nx, ey - ny, x - nx, y - ny,
        ]);
    }
  }

  void _join(double x0, double y0, double x, double y, double x1, double y1) {
    final (n0x, n0y) = _normal(x0, y0, x, y);
    final (n1x, n1y) = _normal(x, y, x1, y1);
    final cross = (x - x0) * (y1 - y) - (y - y0) * (x1 - x);
    if (cross == 0 && n0x * n1x + n0y * n1y > 0) return;
    if (style.join == StrokeJoin.round) return _circle(x, y);
    // Outer side: opposite of the turn direction.
    final s = cross > 0 ? -1.0 : 1.0;
    final ax = x + n0x * s;
    final ay = y + n0y * s;
    final bx = x + n1x * s;
    final by = y + n1y * s;
    if (style.join == StrokeJoin.miter) {
      final cosTheta = (n0x * n1x + n0y * n1y) / (hw * hw);
      // Miter ratio = 1 / sin(angle / 2) = sqrt(2 / (1 + cos)).
      final denom = 1 + cosTheta;
      if (denom > 1e-12) {
        final ratio = math.sqrt(2 / denom);
        if (ratio <= style.miterLimit) {
          final mx = (n0x + n1x) * s;
          final my = (n0y + n1y) * s;
          final ml = math.sqrt(mx * mx + my * my);
          if (ml > 0) {
            final k = ratio * hw / ml;
            _emit([x, y, ax, ay, x + mx * k, y + my * k, bx, by]);
            return;
          }
        }
      }
    }
    _emit([x, y, ax, ay, bx, by]);
  }
}

@internal
final class RasterLayer {
  RasterLayer(
    this.parent,
    this.opacity,
    this.depth,
    this.blendMode,
    this.mask,
    this.filter,
  );

  final Float32List parent;
  final double opacity;
  final int depth;
  final BlendMode blendMode;
  final VectorMask? mask;
  final LayerFilter? filter;
}

/// Samples a device-resolution rendering of one pattern cell, repeated.
@internal
final class RasterPatternShader implements RasterShader {
  RasterPatternShader._(
    this.inv,
    this.tw,
    this.th,
    this.tile,
    this.sx,
    this.sy,
  );

  static RasterPatternShader? create(PatternPaint paint, Affine ctm) {
    if (!(paint.width > 0 && paint.height > 0)) return null;
    final m = ctm.multiply(paint.transform);
    final inv = m.invert();
    if (inv == null) return null;
    final scaleX = math.sqrt(m.a * m.a + m.b * m.b);
    final scaleY = math.sqrt(m.c * m.c + m.d * m.d);
    final tw = (paint.width * scaleX).ceil().clamp(1, 4096);
    final th = (paint.height * scaleY).ceil().clamp(1, 4096);
    final sx = tw / paint.width;
    final sy = th / paint.height;
    final canvas = VectorCanvas(tw, th)..transform = Affine.scaling(sx, sy);
    paint.draw(canvas);
    return RasterPatternShader._(inv, tw, th, canvas._surface, sx, sy);
  }

  final Affine inv;
  final int tw;
  final int th;
  final Float32List tile;
  final double sx;
  final double sy;

  @override
  void shade(double x, double y, Float64List out) {
    // Pattern space -> tile pixels, centered sampling with wrap.
    final u = (inv.a * x + inv.c * y + inv.e) * sx - 0.5;
    final v = (inv.b * x + inv.d * y + inv.f) * sy - 0.5;
    final iu = u.floor();
    final iv = v.floor();
    final fu = u - iu;
    final fv = v - iv;
    out.fillRange(0, 4, 0);
    for (var j = 0; j < 4; j++) {
      final px = (iu + (j & 1)) % tw;
      final py = (iv + (j >> 1)) % th;
      final w = ((j & 1) == 1 ? fu : 1 - fu) * ((j >> 1) == 1 ? fv : 1 - fv);
      final q = (py * tw + px) * 4;
      out[0] += tile[q] * w;
      out[1] += tile[q + 1] * w;
      out[2] += tile[q + 2] * w;
      out[3] += tile[q + 3] * w;
    }
  }
}
