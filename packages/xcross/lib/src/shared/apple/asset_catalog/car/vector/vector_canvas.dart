// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';

// CONTRACT: shared by the SVG and PDF renderers. Signatures here are the
// agreed API; the rasterizer lane fills in the bodies and may add members,
// but must not change or remove the ones below without telling the SVG and
// PDF lanes.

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

  void moveTo(double x, double y) => throw UnimplementedError();
  void lineTo(double x, double y) => throw UnimplementedError();
  void quadTo(double x1, double y1, double x, double y) =>
      throw UnimplementedError();
  void cubicTo(
    double x1,
    double y1,
    double x2,
    double y2,
    double x,
    double y,
  ) => throw UnimplementedError();

  /// SVG elliptical arc (the `A` command) from the current point to (x, y),
  /// converted to cubics. Degenerate radii draw a line, as SVG specifies.
  void arcTo(
    double rx,
    double ry,
    double xAxisRotationDegrees,
    double x,
    double y, {
    required bool largeArc,
    required bool sweep,
  }) => throw UnimplementedError();

  /// Closes the current subpath; the next segment starts at its first point.
  void close() => throw UnimplementedError();

  void addRect(double x, double y, double width, double height) =>
      throw UnimplementedError();

  /// Rounded rectangle with radii clamped as SVG `<rect rx ry>` does.
  void addRoundRect(
    double x,
    double y,
    double width,
    double height,
    double rx,
    double ry,
  ) => throw UnimplementedError();

  void addEllipse(double cx, double cy, double rx, double ry) =>
      throw UnimplementedError();

  /// The current point, or null before the first moveTo.
  (double, double)? get currentPoint => throw UnimplementedError();

  bool get isEmpty => throw UnimplementedError();

  /// A copy with every point mapped through [m].
  VectorPath transformed(Affine m) => throw UnimplementedError();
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
  });

  final double x1;
  final double y1;
  final double x2;
  final double y2;
  final List<GradientStop> stops;
  final GradientSpread spread;
  final Affine transform;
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
}

/// Immediate-mode rasterizer onto a transparent [width] x [height] pixel
/// surface. Paths are given in user space and mapped to pixels through the
/// current [transform]. Anti-aliased, source-over compositing.
@internal
final class VectorCanvas {
  VectorCanvas(this.width, this.height);

  final int width;
  final int height;

  /// User space to pixel space. Starts as identity.
  Affine get transform => throw UnimplementedError();
  set transform(Affine value) => throw UnimplementedError();

  /// Sets the transform to `transform.multiply(m)`.
  void concat(Affine m) => throw UnimplementedError();

  /// Pushes transform and clip.
  void save() => throw UnimplementedError();

  /// Pops what the matching [save] pushed.
  void restore() => throw UnimplementedError();

  /// Intersects the clip with [path] (user space, current transform).
  void clip(VectorPath path, {FillRule rule = FillRule.nonZero}) =>
      throw UnimplementedError();

  void fill(
    VectorPath path,
    VectorPaint paint, {
    FillRule rule = FillRule.nonZero,
    double opacity = 1,
  }) => throw UnimplementedError();

  void stroke(
    VectorPath path,
    StrokeStyle style,
    VectorPaint paint, {
    double opacity = 1,
  }) => throw UnimplementedError();

  /// Starts an offscreen layer; drawing goes there until [endLayer], which
  /// composites it with [opacity] (group opacity: SVG `opacity` on a group,
  /// PDF transparency groups). Layers nest. Also does [save]/[restore].
  void beginLayer({double opacity = 1}) => throw UnimplementedError();
  void endLayer() => throw UnimplementedError();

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
  }) => throw UnimplementedError();

  /// The surface as premultiplied BGRA.
  BitmapSource toBitmap() => throw UnimplementedError();
}
