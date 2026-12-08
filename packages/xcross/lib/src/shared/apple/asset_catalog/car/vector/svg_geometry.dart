// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';

const _kappa = 0.5522847498307936;

/// An axis-aligned box (x0, y0) - (x1, y1).
@internal
typedef SvgBox = ({double x0, double y0, double x1, double y1});

/// A path recorded with lines and Béziers only (arcs become cubics), so it
/// can be merged and mapped through any [Affine] before being handed to the
/// canvas.
@internal
final class SvgPath {
  static const _move = 0;
  static const _line = 1;
  static const _quad = 2;
  static const _cubic = 3;
  static const _close = 4;

  final List<int> _verbs = [];
  final List<double> _points = [];
  double _x = 0;
  double _y = 0;
  double _startX = 0;
  double _startY = 0;
  bool _hasCurrent = false;
  bool _closed = false;

  bool get isEmpty => _verbs.isEmpty;

  double get currentX => _x;
  double get currentY => _y;
  bool get hasCurrent => _hasCurrent;

  void moveTo(double x, double y) {
    _verbs.add(_move);
    _points
      ..add(x)
      ..add(y);
    _x = _startX = x;
    _y = _startY = y;
    _hasCurrent = true;
    _closed = false;
  }

  void _ensureStart() {
    if (!_hasCurrent) {
      moveTo(0, 0);
    } else if (_closed) {
      moveTo(_startX, _startY);
    }
  }

  void lineTo(double x, double y) {
    _ensureStart();
    _verbs.add(_line);
    _points
      ..add(x)
      ..add(y);
    _x = x;
    _y = y;
  }

  void quadTo(double x1, double y1, double x, double y) {
    _ensureStart();
    _verbs.add(_quad);
    _points.addAll([x1, y1, x, y]);
    _x = x;
    _y = y;
  }

  void cubicTo(double x1, double y1, double x2, double y2, double x, double y) {
    _ensureStart();
    _verbs.add(_cubic);
    _points.addAll([x1, y1, x2, y2, x, y]);
    _x = x;
    _y = y;
  }

  void close() {
    if (!_hasCurrent || _closed) return;
    _verbs.add(_close);
    _x = _startX;
    _y = _startY;
    _closed = true;
  }

  /// SVG elliptical arc, endpoint parameterization (SVG 1.1 F.6).
  void arcTo(
    double rx,
    double ry,
    double rotationDegrees,
    double x,
    double y, {
    required bool largeArc,
    required bool sweep,
  }) {
    _ensureStart();
    final x0 = _x;
    final y0 = _y;
    if (x0 == x && y0 == y) return;
    var rX = rx.abs();
    var rY = ry.abs();
    if (rX == 0 || rY == 0) {
      lineTo(x, y);
      return;
    }
    final phi = rotationDegrees * math.pi / 180;
    final cosPhi = math.cos(phi);
    final sinPhi = math.sin(phi);
    final dx2 = (x0 - x) / 2;
    final dy2 = (y0 - y) / 2;
    final x1p = cosPhi * dx2 + sinPhi * dy2;
    final y1p = -sinPhi * dx2 + cosPhi * dy2;
    final lambda = (x1p * x1p) / (rX * rX) + (y1p * y1p) / (rY * rY);
    if (lambda > 1) {
      final s = math.sqrt(lambda);
      rX *= s;
      rY *= s;
    }
    final rx2 = rX * rX;
    final ry2 = rY * rY;
    final den = rx2 * y1p * y1p + ry2 * x1p * x1p;
    final num = rx2 * ry2 - den;
    var coef = den == 0 ? 0.0 : math.sqrt(math.max(0, num / den));
    if (largeArc == sweep) coef = -coef;
    final cxp = coef * rX * y1p / rY;
    final cyp = -coef * rY * x1p / rX;
    final cx = cosPhi * cxp - sinPhi * cyp + (x0 + x) / 2;
    final cy = sinPhi * cxp + cosPhi * cyp + (y0 + y) / 2;
    double angle(double ux, double uy, double vx, double vy) =>
        math.atan2(ux * vy - uy * vx, ux * vx + uy * vy);
    final theta1 = angle(1, 0, (x1p - cxp) / rX, (y1p - cyp) / rY);
    var delta = angle(
      (x1p - cxp) / rX,
      (y1p - cyp) / rY,
      (-x1p - cxp) / rX,
      (-y1p - cyp) / rY,
    );
    if (!sweep && delta > 0) delta -= 2 * math.pi;
    if (sweep && delta < 0) delta += 2 * math.pi;
    final segments = math.max(1, (delta.abs() / (math.pi / 2) - 1e-9).ceil());
    final step = delta / segments;
    final t = 4 / 3 * math.tan(step / 4);
    var a1 = theta1;
    var p1x = x0;
    var p1y = y0;
    for (var i = 0; i < segments; i++) {
      final a2 = a1 + step;
      final cos1 = math.cos(a1);
      final sin1 = math.sin(a1);
      final cos2 = math.cos(a2);
      final sin2 = math.sin(a2);
      final d1x = -rX * sin1 * cosPhi - rY * cos1 * sinPhi;
      final d1y = -rX * sin1 * sinPhi + rY * cos1 * cosPhi;
      final d2x = -rX * sin2 * cosPhi - rY * cos2 * sinPhi;
      final d2y = -rX * sin2 * sinPhi + rY * cos2 * cosPhi;
      final last = i == segments - 1;
      final p2x = last ? x : cx + rX * cos2 * cosPhi - rY * sin2 * sinPhi;
      final p2y = last ? y : cy + rX * cos2 * sinPhi + rY * sin2 * cosPhi;
      cubicTo(
        p1x + t * d1x,
        p1y + t * d1y,
        p2x - t * d2x,
        p2y - t * d2y,
        p2x,
        p2y,
      );
      p1x = p2x;
      p1y = p2y;
      a1 = a2;
    }
  }

  void addRect(double x, double y, double w, double h) {
    moveTo(x, y);
    lineTo(x + w, y);
    lineTo(x + w, y + h);
    lineTo(x, y + h);
    close();
  }

  void addRoundRect(
    double x,
    double y,
    double w,
    double h,
    double rx,
    double ry,
  ) {
    final rX = math.min(rx, w / 2);
    final rY = math.min(ry, h / 2);
    if (rX <= 0 || rY <= 0) {
      addRect(x, y, w, h);
      return;
    }
    final kx = rX * _kappa;
    final ky = rY * _kappa;
    final r = x + w;
    final b = y + h;
    moveTo(x + rX, y);
    lineTo(r - rX, y);
    cubicTo(r - rX + kx, y, r, y + rY - ky, r, y + rY);
    lineTo(r, b - rY);
    cubicTo(r, b - rY + ky, r - rX + kx, b, r - rX, b);
    lineTo(x + rX, b);
    cubicTo(x + rX - kx, b, x, b - rY + ky, x, b - rY);
    lineTo(x, y + rY);
    cubicTo(x, y + rY - ky, x + rX - kx, y, x + rX, y);
    close();
  }

  void addEllipse(double cx, double cy, double rx, double ry) {
    final kx = rx * _kappa;
    final ky = ry * _kappa;
    moveTo(cx + rx, cy);
    cubicTo(cx + rx, cy + ky, cx + kx, cy + ry, cx, cy + ry);
    cubicTo(cx - kx, cy + ry, cx - rx, cy + ky, cx - rx, cy);
    cubicTo(cx - rx, cy - ky, cx - kx, cy - ry, cx, cy - ry);
    cubicTo(cx + kx, cy - ry, cx + rx, cy - ky, cx + rx, cy);
    close();
  }

  /// Appends [other] mapped through [m].
  void append(SvgPath other, [Affine m = Affine.identity]) {
    var p = 0;
    for (final verb in other._verbs) {
      final count = switch (verb) {
        _move || _line => 1,
        _quad => 2,
        _cubic => 3,
        _ => 0,
      };
      _verbs.add(verb);
      for (var i = 0; i < count; i++) {
        final (x, y) = m.apply(other._points[p], other._points[p + 1]);
        _points
          ..add(x)
          ..add(y);
        p += 2;
      }
    }
    if (other._verbs.isNotEmpty) {
      final (x, y) = m.apply(other._x, other._y);
      final (sx, sy) = m.apply(other._startX, other._startY);
      _x = x;
      _y = y;
      _startX = sx;
      _startY = sy;
      _hasCurrent = true;
      _closed = other._closed;
    }
  }

  /// Exact bounds of the geometry (curve extrema included). Null when
  /// empty.
  SvgBox? get bounds {
    if (_points.isEmpty) return null;
    var x0 = double.infinity;
    var y0 = double.infinity;
    var x1 = double.negativeInfinity;
    var y1 = double.negativeInfinity;
    void add(double x, double y) {
      if (x < x0) x0 = x;
      if (x > x1) x1 = x;
      if (y < y0) y0 = y;
      if (y > y1) y1 = y;
    }

    final pts = _points;
    var p = 0;
    var cx = 0.0;
    var cy = 0.0;
    for (final verb in _verbs) {
      switch (verb) {
        case _move || _line:
          cx = pts[p];
          cy = pts[p + 1];
          add(cx, cy);
          p += 2;
        case _quad:
          final qx = pts[p];
          final qy = pts[p + 1];
          final ex = pts[p + 2];
          final ey = pts[p + 3];
          for (final t in [
            _quadExtremum(cx, qx, ex),
            _quadExtremum(cy, qy, ey),
          ]) {
            if (t == null) continue;
            final u = 1 - t;
            add(
              u * u * cx + 2 * u * t * qx + t * t * ex,
              u * u * cy + 2 * u * t * qy + t * t * ey,
            );
          }
          add(ex, ey);
          cx = ex;
          cy = ey;
          p += 4;
        case _cubic:
          final ax = pts[p];
          final ay = pts[p + 1];
          final bx = pts[p + 2];
          final by = pts[p + 3];
          final ex = pts[p + 4];
          final ey = pts[p + 5];
          for (final t in [
            ..._cubicExtrema(cx, ax, bx, ex),
            ..._cubicExtrema(cy, ay, by, ey),
          ]) {
            final u = 1 - t;
            final w0 = u * u * u;
            final w1 = 3 * u * u * t;
            final w2 = 3 * u * t * t;
            final w3 = t * t * t;
            add(
              w0 * cx + w1 * ax + w2 * bx + w3 * ex,
              w0 * cy + w1 * ay + w2 * by + w3 * ey,
            );
          }
          add(ex, ey);
          cx = ex;
          cy = ey;
          p += 6;
      }
    }
    return (x0: x0, y0: y0, x1: x1, y1: y1);
  }

  static double? _quadExtremum(double a, double b, double c) {
    final d = a - 2 * b + c;
    if (d == 0) return null;
    final t = (a - b) / d;
    return t > 0 && t < 1 ? t : null;
  }

  static List<double> _cubicExtrema(
    double p0,
    double p1,
    double p2,
    double p3,
  ) {
    // Derivative / 3: a t^2 + b t + c.
    final a = -p0 + 3 * p1 - 3 * p2 + p3;
    final b = 2 * (p0 - 2 * p1 + p2);
    final c = p1 - p0;
    final roots = <double>[];
    if (a.abs() < 1e-12) {
      if (b != 0) roots.add(-c / b);
    } else {
      final disc = b * b - 4 * a * c;
      if (disc >= 0) {
        final sq = math.sqrt(disc);
        roots
          ..add((-b + sq) / (2 * a))
          ..add((-b - sq) / (2 * a));
      }
    }
    return [
      for (final t in roots)
        if (t > 0 && t < 1) t,
    ];
  }

  /// Marker positions: every vertex with its orientation in radians (the
  /// bisector at interior vertices, as SVG specifies). The first entry is
  /// the path start, the last its end.
  List<({double x, double y, double angle})> markerVertices() {
    final xs = <double>[];
    final ys = <double>[];
    final ins = <double?>[];
    final outs = <double?>[];
    final pts = _points;
    var p = 0;
    var start = -1;
    double dir(double dx, double dy) => math.atan2(dy, dx);
    void vertex(double x, double y, double? inAngle) {
      xs.add(x);
      ys.add(y);
      ins.add(inAngle);
      outs.add(null);
    }

    for (final verb in _verbs) {
      final last = xs.length - 1;
      final cx = last >= 0 ? xs[last] : 0.0;
      final cy = last >= 0 ? ys[last] : 0.0;
      switch (verb) {
        case _move:
          start = xs.length;
          vertex(pts[p], pts[p + 1], null);
          p += 2;
        case _line:
          final x = pts[p];
          final y = pts[p + 1];
          final a = dir(x - cx, y - cy);
          outs[last] = a;
          vertex(x, y, a);
          p += 2;
        case _quad:
          final qx = pts[p];
          final qy = pts[p + 1];
          final x = pts[p + 2];
          final y = pts[p + 3];
          outs[last] = (qx == cx && qy == cy)
              ? dir(x - cx, y - cy)
              : dir(qx - cx, qy - cy);
          vertex(
            x,
            y,
            (qx == x && qy == y) ? dir(x - cx, y - cy) : dir(x - qx, y - qy),
          );
          p += 4;
        case _cubic:
          final ax = pts[p];
          final ay = pts[p + 1];
          final bx = pts[p + 2];
          final by = pts[p + 3];
          final x = pts[p + 4];
          final y = pts[p + 5];
          double first() {
            if (ax != cx || ay != cy) return dir(ax - cx, ay - cy);
            if (bx != cx || by != cy) return dir(bx - cx, by - cy);
            return dir(x - cx, y - cy);
          }

          double end() {
            if (bx != x || by != y) return dir(x - bx, y - by);
            if (ax != x || ay != y) return dir(x - ax, y - ay);
            return dir(x - cx, y - cy);
          }

          outs[last] = first();
          vertex(x, y, end());
          p += 6;
        default:
          if (start < 0) break;
          final sx = xs[start];
          final sy = ys[start];
          final a = dir(sx - cx, sy - cy);
          outs[last] = a;
          vertex(sx, sy, a);
          outs[xs.length - 1] = outs[start];
          ins[start] = a;
      }
    }
    return [
      for (var i = 0; i < xs.length; i++)
        (x: xs[i], y: ys[i], angle: _bisect(ins[i], outs[i])),
    ];
  }

  static double _bisect(double? a, double? b) {
    if (a == null) return b ?? 0;
    if (b == null) return a;
    var d = b - a;
    while (d > math.pi) {
      d -= 2 * math.pi;
    }
    while (d <= -math.pi) {
      d += 2 * math.pi;
    }
    return a + d / 2;
  }

  VectorPath toVectorPath() {
    final path = VectorPath();
    var p = 0;
    final pts = _points;
    for (final verb in _verbs) {
      switch (verb) {
        case _move:
          path.moveTo(pts[p], pts[p + 1]);
          p += 2;
        case _line:
          path.lineTo(pts[p], pts[p + 1]);
          p += 2;
        case _quad:
          path.quadTo(pts[p], pts[p + 1], pts[p + 2], pts[p + 3]);
          p += 4;
        case _cubic:
          path.cubicTo(
            pts[p],
            pts[p + 1],
            pts[p + 2],
            pts[p + 3],
            pts[p + 4],
            pts[p + 5],
          );
          p += 6;
        default:
          path.close();
      }
    }
    return path;
  }

  /// A debug form such as `M0,0 L1,0 Z`, used by tests.
  @override
  String toString() {
    final out = StringBuffer();
    var p = 0;
    String n(double v) {
      final r = (v * 1000).round() / 1000;
      return r == r.roundToDouble() ? r.toInt().toString() : r.toString();
    }

    for (final verb in _verbs) {
      if (out.isNotEmpty) out.write(' ');
      final (letter, count) = switch (verb) {
        _move => ('M', 1),
        _line => ('L', 1),
        _quad => ('Q', 2),
        _cubic => ('C', 3),
        _ => ('Z', 0),
      };
      out.write(letter);
      for (var i = 0; i < count; i++) {
        if (i > 0) out.write(' ');
        out.write('${n(_points[p])},${n(_points[p + 1])}');
        p += 2;
      }
    }
    return out.toString();
  }
}

final _numberPattern = RegExp(r'[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?');

/// All numbers in [source] (`1-2.5.5` is 1, -2.5, 0.5).
@internal
List<double> svgNumbers(String source) => [
  for (final m in _numberPattern.allMatches(source)) double.parse(m[0]!),
];

/// Bounds of [box] after mapping its corners through [m].
@internal
SvgBox svgMapBox(SvgBox box, Affine m) {
  final corners = [
    m.apply(box.x0, box.y0),
    m.apply(box.x1, box.y0),
    m.apply(box.x0, box.y1),
    m.apply(box.x1, box.y1),
  ];
  var x0 = double.infinity;
  var y0 = double.infinity;
  var x1 = double.negativeInfinity;
  var y1 = double.negativeInfinity;
  for (final (x, y) in corners) {
    x0 = math.min(x0, x);
    y0 = math.min(y0, y);
    x1 = math.max(x1, x);
    y1 = math.max(y1, y);
  }
  return (x0: x0, y0: y0, x1: x1, y1: y1);
}

@internal
SvgBox? svgUnionBox(SvgBox? a, SvgBox? b) {
  if (a == null) return b;
  if (b == null) return a;
  return (
    x0: math.min(a.x0, b.x0),
    y0: math.min(a.y0, b.y0),
    x1: math.max(a.x1, b.x1),
    y1: math.max(a.y1, b.y1),
  );
}

final _transformPattern = RegExp(
  '(matrix|translateX|translateY|translate|scaleX|scaleY|scale|rotate|'
  r'skewX|skewY|skew)\s*\(([^)]*)\)',
);

/// Parses an SVG `transform` list. Invalid input gives identity.
@internal
Affine svgParseTransform(String? source) {
  if (source == null || source.trim().isEmpty) return Affine.identity;
  var result = Affine.identity;
  for (final m in _transformPattern.allMatches(source)) {
    final args = svgNumbers(m[2]!);
    double arg(int i, [double fallback = 0]) =>
        i < args.length ? args[i] : fallback;
    final Affine t;
    switch (m[1]) {
      case 'matrix':
        if (args.length != 6) return Affine.identity;
        t = Affine(args[0], args[1], args[2], args[3], args[4], args[5]);
      case 'translate':
        if (args.isEmpty) return Affine.identity;
        t = Affine.translation(arg(0), arg(1));
      case 'scale':
        if (args.isEmpty) return Affine.identity;
        t = Affine.scaling(arg(0), arg(1, arg(0)));
      case 'rotate':
        if (args.isEmpty) return Affine.identity;
        final r = Affine.rotation(arg(0) * math.pi / 180);
        if (args.length >= 3) {
          t = Affine.translation(
            arg(1),
            arg(2),
          ).multiply(r).multiply(Affine.translation(-arg(1), -arg(2)));
        } else {
          t = r;
        }
      case 'translateX':
        if (args.isEmpty) return Affine.identity;
        t = Affine.translation(arg(0), 0);
      case 'translateY':
        if (args.isEmpty) return Affine.identity;
        t = Affine.translation(0, arg(0));
      case 'scaleX':
        if (args.isEmpty) return Affine.identity;
        t = Affine.scaling(arg(0), 1);
      case 'scaleY':
        if (args.isEmpty) return Affine.identity;
        t = Affine.scaling(1, arg(0));
      case 'skew':
        if (args.isEmpty) return Affine.identity;
        t = Affine(
          1,
          math.tan(arg(1) * math.pi / 180),
          math.tan(arg(0) * math.pi / 180),
          1,
          0,
          0,
        );
      case 'skewX':
        if (args.isEmpty) return Affine.identity;
        t = Affine(1, 0, math.tan(arg(0) * math.pi / 180), 1, 0, 0);
      default:
        if (args.isEmpty) return Affine.identity;
        t = Affine(1, math.tan(arg(0) * math.pi / 180), 0, 1, 0, 0);
    }
    result = result.multiply(t);
  }
  return result;
}

/// Parses SVG path data. Stops at the first error, keeping what was read
/// before it, as SVG specifies.
@internal
SvgPath svgParsePathData(String data) {
  final path = SvgPath();
  final s = data;
  var i = 0;
  final n = s.length;

  bool isWs(int c) => c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D;
  void skipWs() {
    while (i < n && isWs(s.codeUnitAt(i))) {
      i++;
    }
  }

  void skipSep() {
    skipWs();
    if (i < n && s.codeUnitAt(i) == 0x2C) {
      i++;
      skipWs();
    }
  }

  bool isDigit(int c) => c >= 0x30 && c <= 0x39;

  double? number() {
    skipSep();
    final start = i;
    if (i < n && (s[i] == '+' || s[i] == '-')) i++;
    var digits = false;
    while (i < n && isDigit(s.codeUnitAt(i))) {
      i++;
      digits = true;
    }
    if (i < n && s[i] == '.') {
      i++;
      while (i < n && isDigit(s.codeUnitAt(i))) {
        i++;
        digits = true;
      }
    }
    if (!digits) {
      i = start;
      return null;
    }
    if (i < n && (s[i] == 'e' || s[i] == 'E')) {
      var j = i + 1;
      if (j < n && (s[j] == '+' || s[j] == '-')) j++;
      if (j < n && isDigit(s.codeUnitAt(j))) {
        while (j < n && isDigit(s.codeUnitAt(j))) {
          j++;
        }
        i = j;
      }
    }
    return double.tryParse(s.substring(start, i));
  }

  bool? flag() {
    skipSep();
    if (i < n && (s[i] == '0' || s[i] == '1')) {
      return s[i++] == '1';
    }
    return null;
  }

  bool startsNumber() {
    skipSep();
    if (i >= n) return false;
    final c = s.codeUnitAt(i);
    return isDigit(c) || c == 0x2B || c == 0x2D || c == 0x2E;
  }

  String? command;
  var lastCtrlX = 0.0;
  var lastCtrlY = 0.0;
  String? previous;
  skipWs();
  while (i < n) {
    skipWs();
    if (i >= n) break;
    final c = s[i];
    if ('MmZzLlHhVvCcSsQqTtAa'.contains(c)) {
      command = c;
      i++;
    } else if (command == null || !startsNumber()) {
      break;
    } else if (command == 'M') {
      command = 'L';
    } else if (command == 'm') {
      command = 'l';
    } else if (command == 'Z' || command == 'z') {
      break;
    }
    final cmd = command;
    if (!path.hasCurrent && cmd != 'M' && cmd != 'm') break;
    final relative = cmd.toLowerCase() == cmd;
    final ox = relative ? path.currentX : 0.0;
    final oy = relative ? path.currentY : 0.0;
    var ok = true;
    switch (cmd.toUpperCase()) {
      case 'Z':
        path.close();
      case 'M':
        final x = number();
        final y = number();
        if (x == null || y == null) {
          ok = false;
        } else {
          path.moveTo(ox + x, oy + y);
        }
      case 'L':
        final x = number();
        final y = number();
        if (x == null || y == null) {
          ok = false;
        } else {
          path.lineTo(ox + x, oy + y);
        }
      case 'H':
        final x = number();
        if (x == null) {
          ok = false;
        } else {
          path.lineTo(ox + x, path.currentY);
        }
      case 'V':
        final y = number();
        if (y == null) {
          ok = false;
        } else {
          path.lineTo(path.currentX, oy + y);
        }
      case 'C':
        final v = [for (var k = 0; k < 6; k++) number()];
        if (v.contains(null)) {
          ok = false;
        } else {
          path.cubicTo(
            ox + v[0]!,
            oy + v[1]!,
            ox + v[2]!,
            oy + v[3]!,
            ox + v[4]!,
            oy + v[5]!,
          );
          lastCtrlX = ox + v[2]!;
          lastCtrlY = oy + v[3]!;
        }
      case 'S':
        final v = [for (var k = 0; k < 4; k++) number()];
        if (v.contains(null)) {
          ok = false;
        } else {
          final smooth = previous != null && 'CcSs'.contains(previous);
          final x1 = smooth ? 2 * path.currentX - lastCtrlX : path.currentX;
          final y1 = smooth ? 2 * path.currentY - lastCtrlY : path.currentY;
          path.cubicTo(x1, y1, ox + v[0]!, oy + v[1]!, ox + v[2]!, oy + v[3]!);
          lastCtrlX = ox + v[0]!;
          lastCtrlY = oy + v[1]!;
        }
      case 'Q':
        final v = [for (var k = 0; k < 4; k++) number()];
        if (v.contains(null)) {
          ok = false;
        } else {
          path.quadTo(ox + v[0]!, oy + v[1]!, ox + v[2]!, oy + v[3]!);
          lastCtrlX = ox + v[0]!;
          lastCtrlY = oy + v[1]!;
        }
      case 'T':
        final x = number();
        final y = number();
        if (x == null || y == null) {
          ok = false;
        } else {
          final smooth = previous != null && 'QqTt'.contains(previous);
          final x1 = smooth ? 2 * path.currentX - lastCtrlX : path.currentX;
          final y1 = smooth ? 2 * path.currentY - lastCtrlY : path.currentY;
          path.quadTo(x1, y1, ox + x, oy + y);
          lastCtrlX = x1;
          lastCtrlY = y1;
        }
      case 'A':
        final rx = number();
        final ry = number();
        final rot = number();
        final large = flag();
        final sweep = flag();
        final x = number();
        final y = number();
        if (rx == null ||
            ry == null ||
            rot == null ||
            large == null ||
            sweep == null ||
            x == null ||
            y == null) {
          ok = false;
        } else {
          path.arcTo(
            rx,
            ry,
            rot,
            ox + x,
            oy + y,
            largeArc: large,
            sweep: sweep,
          );
        }
    }
    if (!ok) break;
    previous = cmd;
  }
  return path;
}
