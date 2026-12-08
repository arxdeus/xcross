// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/pdf_function.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/pdf_objects.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';

// Shading types 1 (function-based) and 4-7 (triangle meshes, Coons and
// tensor-product patches), rasterized into a device-space RGBA buffer.

/// An RGBA (non-premultiplied) buffer placed at ([x], [y]) in device pixels.
@internal
final class PdfShadingRaster {
  PdfShadingRaster(this.x, this.y, this.width, this.height, this.rgba);

  final int x;
  final int y;
  final int width;
  final int height;
  final Uint8List rgba;
}

/// Big-endian bit reader for mesh streams.
@internal
final class PdfBitReader {
  PdfBitReader(this.data);

  final Uint8List data;
  int _pos = 0;

  bool get hasData => (_pos >> 3) < data.length;

  int read(int n) {
    var v = 0;
    for (var i = 0; i < n; i++) {
      final byte = _pos >> 3;
      final bit = byte < data.length ? (data[byte] >> (7 - (_pos & 7))) & 1 : 0;
      v = v * 2 + bit;
      _pos++;
    }
    return v;
  }

  void align() => _pos = (_pos + 7) & ~7;
}

/// Mesh vertex in device space with its color parameters.
@internal
final class PdfMeshVertex {
  PdfMeshVertex(this.x, this.y, this.c);

  final double x;
  final double y;
  final List<double> c;
}

@internal
final class PdfShadingRasterizer {
  PdfShadingRasterizer(this.doc, this.warn);

  final PdfDocument doc;
  final void Function(String feature) warn;

  /// Renders the shading [obj] whose space maps to device pixels through
  /// [toDevice], clipped to a [cw] x [ch] surface. Null when unsupported
  /// or empty.
  PdfShadingRaster? rasterize(Object? obj, Affine toDevice, int cw, int ch) {
    final s = doc.resolve(obj);
    final d = doc.dict(s);
    if (d == null) return null;
    final type = doc.number(d['ShadingType'])?.toInt();
    final cs = PdfColorSpace.from(doc, d['ColorSpace'], null, warn);
    if (cs == null) return null;
    final fn = d['Function'] == null
        ? null
        : PdfFunction.from(doc, d['Function']);
    try {
      switch (type) {
        case 1:
          if (fn == null) return null;
          return _functionBased(d, cs, fn, toDevice, cw, ch);
        case 4 || 5 || 6 || 7:
          if (s is! PdfStream) return null;
          final tris = <PdfMeshVertex>[];
          final data = doc.decodeStream(s).$1;
          final nc = fn != null ? 1 : cs.components;
          if (type == 4 || type == 5) {
            _readTriangles(d, data, nc, toDevice, tris, type == 5);
          } else {
            _readPatches(d, data, nc, toDevice, tris, type == 7);
          }
          return _rasterTriangles(tris, cs, fn, d, cw, ch);
      }
    } on Object {
      return null;
    }
    warn('shading type $type');
    return null;
  }

  // ---- type 1 -----------------------------------------------------------

  PdfShadingRaster? _functionBased(
    Map<String, Object?> d,
    PdfColorSpace cs,
    PdfFunction fn,
    Affine toDevice,
    int cw,
    int ch,
  ) {
    final domain = doc.numbers(d['Domain']) ?? const [0.0, 1.0, 0.0, 1.0];
    final m = doc.numbers(d['Matrix']);
    final matrix = m != null && m.length == 6
        ? Affine(m[0], m[1], m[2], m[3], m[4], m[5])
        : Affine.identity;
    final full = toDevice.multiply(matrix);
    final inv = full.invert();
    if (inv == null) return null;
    final corners = [
      full.apply(domain[0], domain[2]),
      full.apply(domain[1], domain[2]),
      full.apply(domain[1], domain[3]),
      full.apply(domain[0], domain[3]),
    ];
    final box = _bounds(corners.map((p) => p.$1), corners.map((p) => p.$2));
    final (x0, y0, x1, y1) = _clipBox(box, cw, ch);
    final w = x1 - x0;
    final h = y1 - y0;
    if (w <= 0 || h <= 0) return null;
    final out = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final (u, v) = inv.apply(x0 + x + 0.5, y0 + y + 0.5);
        if (u < domain[0] || u > domain[1] || v < domain[2] || v > domain[3]) {
          continue;
        }
        final col = cs.toRgb(fn([u, v]));
        final o = (y * w + x) * 4;
        out[o] = (col.red * 255).round();
        out[o + 1] = (col.green * 255).round();
        out[o + 2] = (col.blue * 255).round();
        out[o + 3] = 255;
      }
    }
    return PdfShadingRaster(x0, y0, w, h, out);
  }

  static (double, double, double, double) _bounds(
    Iterable<double> xs,
    Iterable<double> ys,
  ) => (
    xs.reduce(math.min),
    ys.reduce(math.min),
    xs.reduce(math.max),
    ys.reduce(math.max),
  );

  static (int, int, int, int) _clipBox(
    (double, double, double, double) b,
    int cw,
    int ch,
  ) => (
    math.max(0, b.$1.floor()),
    math.max(0, b.$2.floor()),
    math.min(cw, b.$3.ceil()),
    math.min(ch, b.$4.ceil()),
  );

  // ---- mesh decoding ----------------------------------------------------

  List<double> _decodeArray(Map<String, Object?> d, int nc) {
    final dec = doc.numbers(d['Decode']);
    if (dec == null || dec.length < 4 + 2 * nc) {
      throw const FormatException('shading Decode');
    }
    return dec;
  }

  double _scale(int v, int bits, double lo, double hi) {
    final max = math.pow(2, bits) - 1;
    return lo + v * (hi - lo) / max;
  }

  (double, double) _readPoint(
    PdfBitReader r,
    int bpc,
    List<double> dec,
    Affine toDevice,
  ) {
    final x = _scale(r.read(bpc), bpc, dec[0], dec[1]);
    final y = _scale(r.read(bpc), bpc, dec[2], dec[3]);
    return toDevice.apply(x, y);
  }

  List<double> _readColor(
    PdfBitReader r,
    int bpcomp,
    List<double> dec,
    int nc,
  ) => [
    for (var i = 0; i < nc; i++)
      _scale(r.read(bpcomp), bpcomp, dec[4 + 2 * i], dec[5 + 2 * i]),
  ];

  void _readTriangles(
    Map<String, Object?> d,
    Uint8List data,
    int nc,
    Affine toDevice,
    List<PdfMeshVertex> tris,
    bool lattice,
  ) {
    final bpcoord = doc.number(d['BitsPerCoordinate'])!.toInt();
    final bpcomp = doc.number(d['BitsPerComponent'])!.toInt();
    final bpflag = lattice ? 0 : doc.number(d['BitsPerFlag'])!.toInt();
    final dec = _decodeArray(d, nc);
    final r = PdfBitReader(data);
    PdfMeshVertex vertex() {
      final (x, y) = _readPoint(r, bpcoord, dec, toDevice);
      final c = _readColor(r, bpcomp, dec, nc);
      return PdfMeshVertex(x, y, c);
    }

    if (lattice) {
      final perRow = doc.number(d['VerticesPerRow'])!.toInt();
      if (perRow < 2) return;
      final rows = <List<PdfMeshVertex>>[];
      while (r.hasData && rows.length < 1 << 16) {
        final row = <PdfMeshVertex>[];
        for (var i = 0; i < perRow; i++) {
          row.add(vertex());
        }
        rows.add(row);
      }
      for (var j = 0; j + 1 < rows.length; j++) {
        for (var i = 0; i + 1 < perRow; i++) {
          final a = rows[j][i];
          final b = rows[j][i + 1];
          final c = rows[j + 1][i];
          final e = rows[j + 1][i + 1];
          tris.addAll([a, b, c, b, e, c]);
        }
      }
      return;
    }
    PdfMeshVertex? va;
    PdfMeshVertex? vb;
    PdfMeshVertex? vc;
    final pending = <PdfMeshVertex>[];
    while (r.hasData && tris.length < 3 << 20) {
      final f = r.read(bpflag);
      final v = vertex();
      r.align();
      if (f == 0 || va == null) {
        pending.add(v);
        if (pending.length == 3) {
          va = pending[0];
          vb = pending[1];
          vc = pending[2];
          tris.addAll(pending);
          pending.clear();
        }
        continue;
      }
      pending.clear();
      if (f == 1) {
        va = vb;
        vb = vc;
      } else {
        vb = vc;
      }
      vc = v;
      tris.addAll([va!, vb!, vc]);
    }
  }

  void _readPatches(
    Map<String, Object?> d,
    Uint8List data,
    int nc,
    Affine toDevice,
    List<PdfMeshVertex> tris,
    bool tensor,
  ) {
    final bpcoord = doc.number(d['BitsPerCoordinate'])!.toInt();
    final bpcomp = doc.number(d['BitsPerComponent'])!.toInt();
    final bpflag = doc.number(d['BitsPerFlag'])!.toInt();
    final dec = _decodeArray(d, nc);
    final r = PdfBitReader(data);
    // p[i][j]: i = u index, j = v index.
    List<List<(double, double)>>? prev;
    List<List<double>>? prevC; // c00, c03, c33, c30
    var patches = 0;
    while (r.hasData && patches++ < 1 << 16) {
      final f = r.read(bpflag);
      if (f != 0 && prev == null) break;
      final p = List.generate(4, (_) => List.filled(4, (0.0, 0.0)));
      final c = List<List<double>>.filled(4, const []);
      // Boundary order (i, j) for the 12 points.
      const order = [
        (0, 0), (0, 1), (0, 2), (0, 3), (1, 3), (2, 3), //
        (3, 3), (3, 2), (3, 1), (3, 0), (2, 0), (1, 0),
      ];
      var start = 0;
      if (f != 0) {
        final q = prev!;
        final qc = prevC!;
        final edge = switch (f) {
          1 => [q[0][3], q[1][3], q[2][3], q[3][3]],
          2 => [q[3][3], q[3][2], q[3][1], q[3][0]],
          _ => [q[3][0], q[2][0], q[1][0], q[0][0]],
        };
        final ec = switch (f) {
          1 => [qc[1], qc[2]],
          2 => [qc[2], qc[3]],
          _ => [qc[3], qc[0]],
        };
        for (var k = 0; k < 4; k++) {
          final (i, j) = order[k];
          p[i][j] = edge[k];
        }
        c[0] = ec[0];
        c[1] = ec[1];
        start = 4;
      }
      for (var k = start; k < 12; k++) {
        final (i, j) = order[k];
        p[i][j] = _readPoint(r, bpcoord, dec, toDevice);
      }
      if (tensor) {
        for (final (i, j) in const [(1, 1), (1, 2), (2, 2), (2, 1)]) {
          p[i][j] = _readPoint(r, bpcoord, dec, toDevice);
        }
      }
      for (var k = f != 0 ? 2 : 0; k < 4; k++) {
        c[k] = _readColor(r, bpcomp, dec, nc);
      }
      r.align();
      if (!tensor) _coonsInterior(p);
      _tessellate(p, c, tris);
      prev = p;
      prevC = c;
    }
  }

  static void _coonsInterior(List<List<(double, double)>> p) {
    (double, double) comb(List<(double, (double, double))> terms) {
      var x = 0.0;
      var y = 0.0;
      for (final (k, pt) in terms) {
        x += k * pt.$1;
        y += k * pt.$2;
      }
      return (x / 9, y / 9);
    }

    p[1][1] = comb([
      (-4, p[0][0]), (6, p[0][1]), (6, p[1][0]), (-2, p[0][3]), //
      (-2, p[3][0]), (3, p[3][1]), (3, p[1][3]), (-1, p[3][3]),
    ]);
    p[1][2] = comb([
      (-4, p[0][3]), (6, p[0][2]), (6, p[1][3]), (-2, p[0][0]), //
      (-2, p[3][3]), (3, p[3][2]), (3, p[1][0]), (-1, p[3][0]),
    ]);
    p[2][1] = comb([
      (-4, p[3][0]), (6, p[3][1]), (6, p[2][0]), (-2, p[3][3]), //
      (-2, p[0][0]), (3, p[0][1]), (3, p[2][3]), (-1, p[0][3]),
    ]);
    p[2][2] = comb([
      (-4, p[3][3]), (6, p[3][2]), (6, p[2][3]), (-2, p[3][0]), //
      (-2, p[0][3]), (3, p[0][2]), (3, p[2][0]), (-1, p[0][0]),
    ]);
  }

  static void _tessellate(
    List<List<(double, double)>> p,
    List<List<double>> c,
    List<PdfMeshVertex> tris,
  ) {
    // Subdivision count from the control polygon size in device pixels.
    var minX = double.infinity;
    var maxX = -double.infinity;
    var minY = double.infinity;
    var maxY = -double.infinity;
    for (final row in p) {
      for (final (x, y) in row) {
        minX = math.min(minX, x);
        maxX = math.max(maxX, x);
        minY = math.min(minY, y);
        maxY = math.max(maxY, y);
      }
    }
    final extent = math.max(maxX - minX, maxY - minY);
    final n = (extent / 4).ceil().clamp(2, 64);
    List<double> bern(double t) {
      final s = 1 - t;
      return [s * s * s, 3 * t * s * s, 3 * t * t * s, t * t * t];
    }

    final grid = <PdfMeshVertex>[];
    for (var vi = 0; vi <= n; vi++) {
      final v = vi / n;
      final bv = bern(v);
      for (var ui = 0; ui <= n; ui++) {
        final u = ui / n;
        final bu = bern(u);
        var x = 0.0;
        var y = 0.0;
        for (var i = 0; i < 4; i++) {
          for (var j = 0; j < 4; j++) {
            final w = bu[i] * bv[j];
            x += w * p[i][j].$1;
            y += w * p[i][j].$2;
          }
        }
        // c00 at (0,0), c03 at (0,1), c33 at (1,1), c30 at (1,0).
        final col = [
          for (var k = 0; k < c[0].length; k++)
            (1 - u) * (1 - v) * c[0][k] +
                (1 - u) * v * c[1][k] +
                u * v * c[2][k] +
                u * (1 - v) * c[3][k],
        ];
        grid.add(PdfMeshVertex(x, y, col));
      }
    }
    for (var vi = 0; vi < n; vi++) {
      for (var ui = 0; ui < n; ui++) {
        final a = grid[vi * (n + 1) + ui];
        final b = grid[vi * (n + 1) + ui + 1];
        final e = grid[(vi + 1) * (n + 1) + ui];
        final f = grid[(vi + 1) * (n + 1) + ui + 1];
        tris.addAll([a, b, e, b, f, e]);
      }
    }
  }

  // ---- triangle rasterization -------------------------------------------

  PdfShadingRaster? _rasterTriangles(
    List<PdfMeshVertex> tris,
    PdfColorSpace cs,
    PdfFunction? fn,
    Map<String, Object?> d,
    int cw,
    int ch,
  ) {
    if (tris.length < 3) return null;
    final box = _bounds(tris.map((v) => v.x), tris.map((v) => v.y));
    final (x0, y0, x1, y1) = _clipBox(box, cw, ch);
    final w = x1 - x0;
    final h = y1 - y0;
    if (w <= 0 || h <= 0) return null;
    final out = Uint8List(w * h * 4);
    // Function shadings: a 1024-entry color lookup over the parameter.
    Uint8List? lut;
    var t0 = 0.0;
    var t1 = 1.0;
    if (fn != null) {
      // The parameter range is the Decode range of the single component.
      final dec = doc.numbers(d['Decode'])!;
      t0 = dec[4];
      t1 = dec[5];
      lut = Uint8List(1024 * 3);
      for (var i = 0; i < 1024; i++) {
        final col = cs.toRgb(fn([t0 + (t1 - t0) * i / 1023]));
        lut[i * 3] = (col.red * 255).round();
        lut[i * 3 + 1] = (col.green * 255).round();
        lut[i * 3 + 2] = (col.blue * 255).round();
      }
    }
    final nc = tris.first.c.length;
    final px = List<double>.filled(nc, 0);
    for (var t = 0; t + 2 < tris.length; t += 3) {
      final a = tris[t];
      final b = tris[t + 1];
      final c = tris[t + 2];
      final area = (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y);
      if (area.abs() < 1e-12) continue;
      final minX = math.max(x0, math.min(a.x, math.min(b.x, c.x)).floor());
      final maxX = math.min(x1, math.max(a.x, math.max(b.x, c.x)).ceil());
      final minY = math.max(y0, math.min(a.y, math.min(b.y, c.y)).floor());
      final maxY = math.min(y1, math.max(a.y, math.max(b.y, c.y)).ceil());
      for (var y = minY; y < maxY; y++) {
        final cy = y + 0.5;
        for (var x = minX; x < maxX; x++) {
          final cx = x + 0.5;
          final w0 = ((b.x - cx) * (c.y - cy) - (c.x - cx) * (b.y - cy)) / area;
          final w1 = ((c.x - cx) * (a.y - cy) - (a.x - cx) * (c.y - cy)) / area;
          final w2 = 1 - w0 - w1;
          const e = -1e-9;
          if (w0 < e || w1 < e || w2 < e) continue;
          final o = ((y - y0) * w + (x - x0)) * 4;
          if (lut != null) {
            final tv = w0 * a.c[0] + w1 * b.c[0] + w2 * c.c[0];
            final k = t1 == t0
                ? 0
                : (((tv - t0) / (t1 - t0)) * 1023).round().clamp(0, 1023);
            out[o] = lut[k * 3];
            out[o + 1] = lut[k * 3 + 1];
            out[o + 2] = lut[k * 3 + 2];
          } else {
            for (var k = 0; k < nc; k++) {
              px[k] = w0 * a.c[k] + w1 * b.c[k] + w2 * c.c[k];
            }
            final col = cs.toRgb(px);
            out[o] = (col.red * 255).round();
            out[o + 1] = (col.green * 255).round();
            out[o + 2] = (col.blue * 255).round();
          }
          out[o + 3] = 255;
        }
      }
    }
    return PdfShadingRaster(x0, y0, w, h, out);
  }
}
