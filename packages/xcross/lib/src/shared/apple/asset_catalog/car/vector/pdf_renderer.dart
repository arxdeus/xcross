// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/pdf_font.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/pdf_function.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/pdf_objects.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/pdf_shading.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/raster_blend.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';

// PDF content stream interpreter. With a null canvas it only walks the
// content (validation and warning collection).

@internal
final class PdfGState {
  PdfGState();

  Affine ctm = Affine.identity;
  PdfColorSpace fillCs = PdfColorSpace.gray;
  PdfColorSpace strokeCs = PdfColorSpace.gray;
  List<double> fillColor = const [0];
  List<double> strokeColor = const [0];
  Object? fillPattern;
  Object? strokePattern;
  double lineWidth = 1;
  StrokeCap cap = StrokeCap.butt;
  StrokeJoin join = StrokeJoin.miter;
  double miterLimit = 10;
  List<double> dash = const [];
  double dashPhase = 0;
  double fillAlpha = 1;
  double strokeAlpha = 1;
  BlendMode blend = BlendMode.normal;
  PdfSoftMask? softMask;
  PdfTextState text = PdfTextState();

  PdfGState copy() => PdfGState()
    ..text = text.copy()
    ..ctm = ctm
    ..fillCs = fillCs
    ..strokeCs = strokeCs
    ..fillColor = fillColor
    ..strokeColor = strokeColor
    ..fillPattern = fillPattern
    ..strokePattern = strokePattern
    ..lineWidth = lineWidth
    ..cap = cap
    ..join = join
    ..miterLimit = miterLimit
    ..dash = dash
    ..dashPhase = dashPhase
    ..fillAlpha = fillAlpha
    ..strokeAlpha = strokeAlpha
    ..blend = blend
    ..softMask = softMask;
}

/// Resource scope of a content stream: its resources and the CTM that maps
/// its default space (where patterns live) to the page space.
@internal
final class PdfScope {
  PdfScope(this.resources, this.base);

  final Map<String, Object?>? resources;
  final Affine base;
}

/// An ExtGState /SMask: the group [group] rendered with the CTM [ctm] that
/// was current when the state was set.
@internal
final class PdfSoftMask {
  PdfSoftMask(
    this.group,
    this.type,
    this.backdrop,
    this.ctm,
    this.scope, [
    this.transfer,
  ]);

  final PdfStream group;
  final MaskType type;
  final VectorColor? backdrop;
  final Affine ctm;
  final PdfScope scope;

  /// The /TR transfer function, null for identity.
  final PdfFunction? transfer;
  VectorMask? cached;
}

@internal
final class PdfRenderer {
  PdfRenderer(this.doc, this.canvas, this.warn);

  final PdfDocument doc;
  final VectorCanvas? canvas;
  final void Function(String feature) warn;

  var _gs = PdfGState();
  final _stack = <PdfGState>[];
  VectorPath _path = VectorPath();
  FillRule? _pendingClip;
  int _formDepth = 0;

  /// The canvas transform for PDF page space (identity CTM).
  Affine _pageBase = Affine.identity;

  /// The last shading that [_shadingPaint] could not express as a paint
  /// (types 1, 4-7), with its shading-to-user transform.
  (Object?, Affine)? _rasterShading;

  /// Text object state: text matrix, line matrix, accumulated clip.
  Affine _tm = Affine.identity;
  Affine _tlm = Affine.identity;
  VectorPath? _textClip;
  final _fonts = <Object, PdfFont>{};
  int _type3Depth = 0;

  /// Inside a d1 (uncolored) Type 3 glyph procedure: color operators are
  /// ignored.
  bool _uncolored = false;

  /// While a Type 3 glyph runs in a clip text mode, painted paths are
  /// collected here (in the text object's user space) and, when
  /// [_clipOnly], not painted.
  VectorPath? _glyphClip;
  Affine _glyphClipBase = Affine.identity;
  bool _clipOnly = false;

  static const _colorOps = {
    'g', 'G', 'rg', 'RG', 'k', 'K', 'cs', 'CS', 'sc', 'scn', 'SC', 'SCN', //
    'sh',
  };

  /// Set inside uncolored tiling pattern cells.
  VectorColor? _forcedColor;

  /// Runs [content] with [resources]. The canvas transform must already map
  /// PDF page space to pixels.
  void run(Uint8List content, Map<String, Object?>? resources) {
    _pageBase = canvas?.transform ?? Affine.identity;
    try {
      _execute(content, PdfScope(resources, Affine.identity));
    } on PdfBudgetExceeded {
      warn(
        'content beyond $_maxOps operators or $_maxPaints paint '
        'operations (self-referencing forms, patterns or glyphs?)',
      );
      while (_stack.isNotEmpty) {
        _restore();
      }
    }
  }

  /// Work limits: nested forms, patterns and Type 3 glyphs can multiply
  /// a small file into exponential work.
  static const _maxOps = 1000000;
  static const _maxPaints = 100000;
  int _ops = 0;
  int _paints = 0;

  void _execute(Uint8List content, PdfScope scope) {
    final lx = PdfLexer(content);
    final operands = <Object?>[];
    final stackDepth = _stack.length;
    while (true) {
      Object? t;
      try {
        t = lx.parse(refs: false);
      } on PdfEof {
        break;
      } on Object {
        warn('malformed content stream');
        break;
      }
      if (t is! PdfOp) {
        if (operands.length > 64) operands.removeAt(0);
        operands.add(t);
        continue;
      }
      if (++_ops > _maxOps) throw const PdfBudgetExceeded();
      try {
        if (t.name == 'BI') {
          _inlineImage(lx, scope);
        } else {
          _op(t.name, operands, scope);
        }
      } on PdfEof {
        break;
      } on PdfBudgetExceeded {
        rethrow;
      } on Object {
        // A bad operand list: skip this operator.
      }
      operands.clear();
    }
    // Unbalanced q: pop to where we started.
    while (_stack.length > stackDepth) {
      _restore();
    }
  }

  double _n(List<Object?> ops, int i) {
    final v = ops[ops.length - i];
    return v is num ? v.toDouble() : 0;
  }

  List<double> _nums(List<Object?> ops) => [
    for (final v in ops)
      if (v is num) v.toDouble(),
  ];

  void _save() {
    _stack.add(_gs.copy());
    canvas?.save();
  }

  void _restore() {
    if (_stack.isEmpty) return;
    _gs = _stack.removeLast();
    canvas?.restore();
  }

  void _concat(Affine m) {
    _gs.ctm = _gs.ctm.multiply(m);
    canvas?.concat(m);
  }

  void _op(String op, List<Object?> ops, PdfScope scope) {
    if (_uncolored && _colorOps.contains(op)) return;
    switch (op) {
      case 'd1':
        if (_type3Depth > 0) _uncolored = true;
      case 'q':
        _save();
      case 'Q':
        _restore();
      case 'cm':
        if (ops.length < 6) return;
        _concat(
          Affine(
            _n(ops, 6),
            _n(ops, 5),
            _n(ops, 4),
            _n(ops, 3),
            _n(ops, 2),
            _n(ops, 1),
          ),
        );
      case 'w':
        _gs.lineWidth = _n(ops, 1).abs();
      case 'J':
        _gs.cap = switch (_n(ops, 1).toInt()) {
          1 => StrokeCap.round,
          2 => StrokeCap.square,
          _ => StrokeCap.butt,
        };
      case 'j':
        _gs.join = switch (_n(ops, 1).toInt()) {
          1 => StrokeJoin.round,
          2 => StrokeJoin.bevel,
          _ => StrokeJoin.miter,
        };
      case 'M':
        _gs.miterLimit = _n(ops, 1);
      case 'd':
        if (ops.length < 2) return;
        final arr = ops[ops.length - 2];
        _setDash(arr is List ? _nums(arr) : const [], _n(ops, 1));
      case 'gs':
        _extGState(ops.last, scope);
      case 'm':
        _path.moveTo(_n(ops, 2), _n(ops, 1));
      case 'l':
        _ensureStart();
        _path.lineTo(_n(ops, 2), _n(ops, 1));
      case 'c':
        _ensureStart();
        _path.cubicTo(
          _n(ops, 6),
          _n(ops, 5),
          _n(ops, 4),
          _n(ops, 3),
          _n(ops, 2),
          _n(ops, 1),
        );
      case 'v':
        _ensureStart();
        final (cx, cy) = _path.currentPoint!;
        _path.cubicTo(cx, cy, _n(ops, 4), _n(ops, 3), _n(ops, 2), _n(ops, 1));
      case 'y':
        _ensureStart();
        final x = _n(ops, 2);
        final y = _n(ops, 1);
        _path.cubicTo(_n(ops, 4), _n(ops, 3), x, y, x, y);
      case 'h':
        if (_path.currentPoint != null) _path.close();
      case 're':
        _path.addRect(_n(ops, 4), _n(ops, 3), _n(ops, 2), _n(ops, 1));
      case 'S':
        _paint(stroke: true, scope: scope);
      case 's':
        if (_path.currentPoint != null) _path.close();
        _paint(stroke: true, scope: scope);
      case 'f' || 'F':
        _paint(fill: FillRule.nonZero, scope: scope);
      case 'f*':
        _paint(fill: FillRule.evenOdd, scope: scope);
      case 'B':
        _paint(fill: FillRule.nonZero, stroke: true, scope: scope);
      case 'B*':
        _paint(fill: FillRule.evenOdd, stroke: true, scope: scope);
      case 'b':
        if (_path.currentPoint != null) _path.close();
        _paint(fill: FillRule.nonZero, stroke: true, scope: scope);
      case 'b*':
        if (_path.currentPoint != null) _path.close();
        _paint(fill: FillRule.evenOdd, stroke: true, scope: scope);
      case 'n':
        _paint(scope: scope);
      case 'W':
        _pendingClip = FillRule.nonZero;
      case 'W*':
        _pendingClip = FillRule.evenOdd;
      case 'g':
        _gs
          ..fillCs = PdfColorSpace.gray
          ..fillColor = _nums(ops)
          ..fillPattern = null;
      case 'G':
        _gs
          ..strokeCs = PdfColorSpace.gray
          ..strokeColor = _nums(ops)
          ..strokePattern = null;
      case 'rg':
        _gs
          ..fillCs = PdfColorSpace.rgb
          ..fillColor = _nums(ops)
          ..fillPattern = null;
      case 'RG':
        _gs
          ..strokeCs = PdfColorSpace.rgb
          ..strokeColor = _nums(ops)
          ..strokePattern = null;
      case 'k':
        _gs
          ..fillCs = PdfColorSpace.cmyk
          ..fillColor = _nums(ops)
          ..fillPattern = null;
      case 'K':
        _gs
          ..strokeCs = PdfColorSpace.cmyk
          ..strokeColor = _nums(ops)
          ..strokePattern = null;
      case 'cs' || 'CS':
        final cs =
            PdfColorSpace.from(doc, ops.last, scope.resources, warn) ??
            PdfColorSpace.gray;
        if (op == 'cs') {
          _gs
            ..fillCs = cs
            ..fillColor = cs.initial
            ..fillPattern = null;
        } else {
          _gs
            ..strokeCs = cs
            ..strokeColor = cs.initial
            ..strokePattern = null;
        }
      case 'sc' || 'scn':
        _gs.fillColor = _nums(ops);
        _gs.fillPattern = _patternOperand(ops, scope);
      case 'SC' || 'SCN':
        _gs.strokeColor = _nums(ops);
        _gs.strokePattern = _patternOperand(ops, scope);
      case 'sh':
        _shFill(ops.last, scope);
      case 'Do':
        _doXObject(ops.last, scope);
      case 'BT':
        _tm = _tlm = Affine.identity;
        _textClip = null;
      case 'ET':
        final clip = _textClip;
        _textClip = null;
        if (clip != null) canvas?.clip(clip);
      case 'Tf':
        if (ops.length < 2) return;
        _gs.text
          ..font = _font(ops[ops.length - 2], scope)
          ..size = _n(ops, 1);
      case 'Tc':
        _gs.text.charSpacing = _n(ops, 1);
      case 'Tw':
        _gs.text.wordSpacing = _n(ops, 1);
      case 'Tz':
        _gs.text.hScale = _n(ops, 1) / 100;
      case 'TL':
        _gs.text.leading = _n(ops, 1);
      case 'Ts':
        _gs.text.rise = _n(ops, 1);
      case 'Tr':
        _gs.text.renderMode = _n(ops, 1).toInt();
      case 'Td':
        _newLine(_n(ops, 2), _n(ops, 1));
      case 'TD':
        _gs.text.leading = -_n(ops, 1);
        _newLine(_n(ops, 2), _n(ops, 1));
      case 'Tm':
        if (ops.length < 6) return;
        _tm = _tlm = Affine(
          _n(ops, 6),
          _n(ops, 5),
          _n(ops, 4),
          _n(ops, 3),
          _n(ops, 2),
          _n(ops, 1),
        );
      case 'T*':
        _newLine(0, -_gs.text.leading);
      case 'Tj':
        _showText(ops.last, scope);
      case "'":
        _newLine(0, -_gs.text.leading);
        _showText(ops.last, scope);
      case '"':
        if (ops.length < 3) return;
        _gs.text
          ..wordSpacing = _n(ops, 3)
          ..charSpacing = _n(ops, 2);
        _newLine(0, -_gs.text.leading);
        _showText(ops.last, scope);
      case 'TJ':
        final arr = ops.last;
        if (arr is! List) return;
        for (final e in arr) {
          if (e is num) {
            _adjust(e.toDouble());
          } else {
            _showText(e, scope);
          }
        }
      case 'd0' || 'ri' || 'i' || 'BX' || 'EX' || 'MP' || 'DP':
      case 'BMC' || 'BDC' || 'EMC':
        break;
    }
  }

  // ---- text -------------------------------------------------------------

  void _newLine(double tx, double ty) {
    _tm = _tlm = _tlm.multiply(Affine.translation(tx, ty));
  }

  PdfFont? _font(Object? name, PdfScope scope) {
    if (name is! String) return null;
    final ref = doc.dict(scope.resources?['Font'])?[name];
    final d = doc.dict(ref);
    if (d == null) {
      warn('missing font /$name');
      return null;
    }
    return _fonts[ref ?? d] ??= PdfFont.load(doc, d, warn);
  }

  /// A TJ number: moves the text position by -[v]/1000 em.
  void _adjust(double v) {
    final t = _gs.text;
    final f = t.font;
    final d = -v / 1000 * t.size;
    if (f != null && f.vertical) {
      _tm = _tm.multiply(Affine.translation(0, d));
    } else {
      _tm = _tm.multiply(Affine.translation(d * t.hScale, 0));
    }
  }

  void _showText(Object? s, PdfScope scope) {
    if (s is! PdfString) return;
    final t = _gs.text;
    final f = t.font;
    if (f == null) return;
    final mode = t.renderMode;
    final fill = mode == 0 || mode == 2 || mode == 4 || mode == 6;
    final stroke = mode == 1 || mode == 2 || mode == 5 || mode == 6;
    final clip = mode >= 4;
    final c = canvas;
    final params = Affine(t.size * t.hScale, 0, 0, t.size, 0, t.rise);
    final type3 = f.charProcs != null;
    final combined = VectorPath();
    for (final (code, isSpace) in f.codes(s.bytes)) {
      _countPaint();
      var glyphMatrix = _tm.multiply(params);
      double w0;
      if (f.vertical) {
        final (w1, vx, vy) = f.verticalMetrics(code);
        glyphMatrix = _tm
            .multiply(Affine.translation(-vx * t.size, -vy * t.size))
            .multiply(params);
        w0 = w1;
      } else {
        w0 = f.width(code);
      }
      if (c != null && type3) {
        if (fill || stroke || clip) {
          _type3Glyph(
            f,
            code,
            glyphMatrix,
            scope,
            clip ? (_textClip ??= VectorPath()) : null,
            clipOnly: !fill && !stroke,
          );
        }
      } else if (c != null) {
        final p = f.path(code);
        if (p != null && !p.isEmpty) {
          combined.addPath(p, glyphMatrix.multiply(f.matrix));
        }
      }
      final spacing = t.charSpacing + (isSpace ? t.wordSpacing : 0);
      if (f.vertical) {
        _tm = _tm.multiply(Affine.translation(0, w0 * t.size + spacing));
      } else {
        _tm = _tm.multiply(
          Affine.translation((w0 * t.size + spacing) * t.hScale, 0),
        );
      }
    }
    if (c == null || combined.isEmpty) return;
    if (fill || stroke) {
      _composite(
        () => _paintPath(
          c,
          combined,
          fill ? FillRule.nonZero : null,
          stroke,
          scope,
        ),
      );
    }
    if (clip) (_textClip ??= VectorPath()).addPath(combined);
  }

  void _type3Glyph(
    PdfFont f,
    int code,
    Affine m,
    PdfScope scope,
    VectorPath? clipSink, {
    required bool clipOnly,
  }) {
    final proc = f.proc(doc, code);
    if (proc == null || _type3Depth > 4) return;
    final savedPath = _path;
    final savedTm = _tm;
    final savedTlm = _tlm;
    final savedClip = _textClip;
    final savedUncolored = _uncolored;
    final savedSink = _glyphClip;
    final savedBase = _glyphClipBase;
    final savedClipOnly = _clipOnly;
    if (clipSink != null) {
      _glyphClip = clipSink;
      _glyphClipBase = _gs.ctm.invert() ?? Affine.identity;
      _clipOnly = clipOnly;
    }
    _uncolored = false;
    _save();
    _concat(m.multiply(f.matrix));
    _path = VectorPath();
    _type3Depth++;
    try {
      _execute(
        doc.decodeStream(proc).$1,
        PdfScope(f.resources ?? scope.resources, scope.base),
      );
    } finally {
      _type3Depth--;
      _restore();
      _path = savedPath;
      _tm = savedTm;
      _tlm = savedTlm;
      _textClip = savedClip;
      _uncolored = savedUncolored;
      _glyphClip = savedSink;
      _glyphClipBase = savedBase;
      _clipOnly = savedClipOnly;
    }
  }

  /// (width, height) from a JPEG's first SOF marker.
  static (int, int)? _jpegSize(Uint8List d) {
    var i = 2;
    while (i + 9 < d.length) {
      if (d[i] != 0xff) return null;
      final m = d[i + 1];
      if (m == 0xff) {
        i++;
        continue;
      }
      final len = (d[i + 2] << 8) | d[i + 3];
      if (m >= 0xc0 && m <= 0xcf && m != 0xc4 && m != 0xc8 && m != 0xcc) {
        return ((d[i + 7] << 8) | d[i + 8], (d[i + 5] << 8) | d[i + 6]);
      }
      i += 2 + len;
    }
    return null;
  }

  void _countPaint() {
    if (++_paints > _maxPaints) throw const PdfBudgetExceeded();
  }

  void _ensureStart() {
    if (_path.currentPoint == null) _path.moveTo(0, 0);
  }

  void _setDash(List<double> arr, double phase) {
    if (arr.isEmpty || arr.every((v) => v <= 0) || arr.any((v) => v < 0)) {
      _gs
        ..dash = const []
        ..dashPhase = 0;
    } else {
      _gs
        ..dash = arr
        ..dashPhase = phase;
    }
  }

  Object? _patternOperand(List<Object?> ops, PdfScope scope) {
    if (ops.isEmpty || ops.last is! String) return null;
    final p = doc.dict(scope.resources?['Pattern'])?[ops.last! as String];
    final resolved = doc.resolve(p);
    if (resolved == null) return null;
    return (resolved, scope);
  }

  void _extGState(Object? name, PdfScope scope) {
    if (name is! String) return;
    final d = doc.dict(doc.dict(scope.resources?['ExtGState'])?[name]);
    if (d == null) return;
    for (final e in d.entries) {
      final v = doc.resolve(e.value);
      switch (e.key) {
        case 'LW':
          if (v is num) _gs.lineWidth = v.toDouble().abs();
        case 'LC':
          if (v is num) _op('J', [v], scope);
        case 'LJ':
          if (v is num) _op('j', [v], scope);
        case 'ML':
          if (v is num) _gs.miterLimit = v.toDouble();
        case 'D':
          if (v is List && v.length == 2) {
            final arr = doc.numbers(v[0]) ?? const [];
            _setDash(arr, doc.number(v[1]) ?? 0);
          }
        case 'CA':
          if (v is num) _gs.strokeAlpha = v.toDouble().clamp(0, 1);
        case 'ca':
          if (v is num) _gs.fillAlpha = v.toDouble().clamp(0, 1);
        case 'BM':
          final bm = v is List && v.isNotEmpty ? doc.resolve(v.first) : v;
          _gs.blend = _blendMode(bm);
        case 'SMask':
          _gs.softMask = _softMask(v, scope);
      }
    }
  }

  BlendMode _blendMode(Object? name) {
    if (name is! String || name == 'Normal' || name == 'Compatible') {
      return BlendMode.normal;
    }
    final lower = name.isEmpty
        ? name
        : name[0].toLowerCase() + name.substring(1);
    for (final m in BlendMode.values) {
      if (m.name == lower) return m;
    }
    warn('blend mode /$name');
    return BlendMode.normal;
  }

  PdfSoftMask? _softMask(Object? v, PdfScope scope) {
    final d = doc.dict(v);
    if (d == null) return null;
    final g = doc.resolve(d['G']);
    if (g is! PdfStream) return null;
    final type = d['S'] == 'Alpha' ? MaskType.alpha : MaskType.luminance;
    VectorColor? backdrop;
    final bc = doc.numbers(d['BC']);
    if (bc != null) {
      final cs = PdfColorSpace.from(
        doc,
        doc.dict(g.dict['Group'])?['CS'],
        scope.resources,
        warn,
      );
      backdrop = cs?.toRgb(bc) ?? PdfColorSpace.gray.toRgb(bc);
    }
    final tr = doc.resolve(d['TR']);
    PdfFunction? transfer;
    if (tr != null && tr != 'Identity') {
      transfer = PdfFunction.from(doc, tr);
      if (transfer == null) warn('soft mask transfer functions');
    }
    return PdfSoftMask(g, type, backdrop, _gs.ctm, scope, transfer);
  }

  /// Runs [body] (which paints) inside a masked layer when a soft mask is
  /// active.
  void _composite(void Function() body) {
    final c = canvas;
    final sm = _gs.softMask;
    if (c == null || sm == null || _formDepth > 24) {
      body();
      return;
    }
    final mask = _maskFor(sm, c);
    final bm = _gs.blend;
    c.beginLayer(blendMode: bm, mask: mask);
    _gs
      ..softMask = null
      ..blend = BlendMode.normal;
    try {
      body();
    } finally {
      _gs
        ..softMask = sm
        ..blend = bm;
      c.endLayer();
    }
  }

  VectorMask _maskFor(PdfSoftMask sm, VectorCanvas c) {
    final cached = sm.cached;
    if (cached != null) return cached;
    final mask = _renderMask(sm, c);
    final tr = sm.transfer;
    if (tr != null) {
      final lut = Float32List(256);
      for (var i = 0; i < 256; i++) {
        final out = tr([i / 255]);
        lut[i] = out.isEmpty ? 0 : out.first.clamp(0, 1).toDouble();
      }
      final cov = mask.coverage;
      for (var i = 0; i < cov.length; i++) {
        cov[i] = lut[(cov[i].clamp(0, 1) * 255).round()];
      }
    }
    return sm.cached = mask;
  }

  VectorMask _renderMask(PdfSoftMask sm, VectorCanvas c) => c.renderMask(
    () {
      c.transform = _pageBase.multiply(sm.ctm);
      final sub = PdfRenderer(doc, c, warn)
        .._pageBase = _pageBase
        .._formDepth = _formDepth + 1;
      sub._gs.ctm = sm.ctm;
      sub._form(sm.group, sm.scope);
    },
    type: sm.type,
    backdrop: sm.backdrop,
  );

  // ---- painting ---------------------------------------------------------

  void _paint({required PdfScope scope, FillRule? fill, bool stroke = false}) {
    _countPaint();
    final path = _path;
    final sink = _glyphClip;
    if (sink != null && (fill != null || stroke)) {
      sink.addPath(path, _glyphClipBase.multiply(_gs.ctm));
    }
    final c = _clipOnly ? null : canvas;
    if (c != null && !path.isEmpty) {
      _composite(() => _paintPath(c, path, fill, stroke, scope));
    } else if (c == null) {
      if (fill != null) _fillPaint(scope);
      if (stroke) _strokePaint(scope);
    }
    if (_pendingClip != null) {
      canvas?.clip(path, rule: _pendingClip!);
      _pendingClip = null;
    }
    _path = VectorPath();
  }

  void _paintPath(
    VectorCanvas c,
    VectorPath path,
    FillRule? fill,
    bool stroke,
    PdfScope scope,
  ) {
    {
      if (fill != null) {
        _rasterShading = null;
        final paint = _fillPaint(scope);
        final raster = _rasterShading;
        if (paint == null && raster != null) {
          c
            ..save()
            ..clip(path, rule: fill);
          _drawRaster(c, raster.$1, raster.$2);
          c.restore();
        }
        if (paint != null) {
          c.fill(
            path,
            paint,
            rule: fill,
            opacity: _gs.fillAlpha,
            blendMode: _gs.blend,
          );
        }
      }
      if (stroke) {
        _rasterShading = null;
        final paint = _strokePaint(scope);
        final raster = _rasterShading;
        var width = _gs.lineWidth;
        if (width == 0) {
          final t = c.transform;
          final det = (t.a * t.d - t.b * t.c).abs();
          width = det > 0 ? 1 / math.sqrt(det) : 1;
        }
        final style = StrokeStyle(
          width: width,
          cap: _gs.cap,
          join: _gs.join,
          miterLimit: _gs.miterLimit,
          dashArray: _gs.dash,
          dashOffset: _gs.dashPhase,
        );
        if (paint == null && raster != null) {
          final mask = c.renderMask(
            () => c.stroke(path, style, const SolidPaint(VectorColor.black)),
            type: MaskType.alpha,
          );
          c.beginLayer(mask: mask);
          _drawRaster(c, raster.$1, raster.$2, _gs.strokeAlpha);
          c.endLayer();
        }
        if (paint != null) {
          c.stroke(
            path,
            style,
            paint,
            opacity: _gs.strokeAlpha,
            blendMode: _gs.blend,
          );
        }
      }
    }
  }

  VectorPaint? _fillPaint(PdfScope scope) =>
      _paintFor(_gs.fillCs, _gs.fillColor, _gs.fillPattern);

  VectorPaint? _strokePaint(PdfScope scope) =>
      _paintFor(_gs.strokeCs, _gs.strokeColor, _gs.strokePattern);

  VectorPaint? _paintFor(PdfColorSpace cs, List<double> color, Object? pat) {
    final forced = _forcedColor;
    if (forced != null) return SolidPaint(forced);
    if (cs is! PdfPatternSpace) return SolidPaint(cs.toRgb(color));
    if (pat is! (Object, PdfScope)) return null;
    final (pattern, pScope) = pat;
    final d = doc.dict(pattern);
    if (d == null) return null;
    final type = doc.number(d['PatternType'])?.toInt();
    final m = doc.numbers(d['Matrix']);
    final patMatrix = m != null && m.length == 6
        ? Affine(m[0], m[1], m[2], m[3], m[4], m[5])
        : Affine.identity;
    final inv = _gs.ctm.invert();
    if (inv == null) return null;
    final t = inv.multiply(pScope.base).multiply(patMatrix);
    if (type == 1) return _tilingPaint(pattern, d, t, cs, color);
    final gsName = d['ExtGState'];
    if (gsName != null) warn('pattern graphics states');
    return _shadingPaint(d['Shading'], t);
  }

  VectorPaint? _tilingPaint(
    Object pattern,
    Map<String, Object?> d,
    Affine transform,
    PdfPatternSpace cs,
    List<double> color,
  ) {
    if (pattern is! PdfStream || _formDepth > 24) return null;
    final xs = (doc.number(d['XStep']) ?? 0).abs();
    final ys = (doc.number(d['YStep']) ?? 0).abs();
    if (xs == 0 || ys == 0) return null;
    final content = doc.decodeStream(pattern).$1;
    final res = doc.dict(d['Resources']);
    final bbox = doc.numbers(d['BBox']);
    final forced = doc.number(d['PaintType']) == 2 ? cs.toRgb(color) : null;
    return PatternPaint(
      width: xs,
      height: ys,
      transform: transform,
      draw: (pc) {
        if (bbox != null && bbox.length == 4) {
          pc.clip(
            VectorPath()..addRect(
              math.min(bbox[0], bbox[2]),
              math.min(bbox[1], bbox[3]),
              (bbox[2] - bbox[0]).abs(),
              (bbox[3] - bbox[1]).abs(),
            ),
          );
        }
        final sub = PdfRenderer(doc, pc, warn)
          .._pageBase = pc.transform
          .._forcedColor = forced
          .._formDepth = _formDepth + 1;
        sub._execute(content, PdfScope(res, Affine.identity));
      },
    );
  }

  VectorPaint? _shadingPaint(Object? obj, Affine transform) {
    final d = doc.dict(obj);
    if (d == null) return null;
    final type = doc.number(d['ShadingType'])?.toInt();
    if (type != 2 && type != 3) {
      if (type == null || type < 1 || type > 7) warn('shading type $type');
      _rasterShading = (obj, transform);
      return null;
    }
    final cs = PdfColorSpace.from(doc, d['ColorSpace'], null, warn);
    final fn = PdfFunction.from(doc, d['Function']);
    final coords = doc.numbers(d['Coords']);
    if (cs == null || fn == null || coords == null) return null;
    final domain = doc.numbers(d['Domain']) ?? const [0.0, 1.0];
    final extend = doc.array(d['Extend']);
    final extStart = extend != null && extend.isNotEmpty && extend[0] == true;
    final extEnd = extend != null && extend.length > 1 && extend[1] == true;
    final n = fn.isLinear ? 2 : 256;
    final stops = <GradientStop>[];
    for (var i = 0; i < n; i++) {
      final f = i / (n - 1);
      final t = domain[0] + f * (domain[1] - domain[0]);
      stops.add(GradientStop(f, cs.toRgb(fn([t]))));
    }
    if (type == 2) {
      if (coords.length < 4) return null;
      return LinearGradientPaint(
        x1: coords[0],
        y1: coords[1],
        x2: coords[2],
        y2: coords[3],
        stops: stops,
        transform: transform,
        extendStart: extStart,
        extendEnd: extEnd,
      );
    }
    if (coords.length < 6) return null;
    return RadialGradientPaint(
      fx: coords[0],
      fy: coords[1],
      fr: coords[2],
      cx: coords[3],
      cy: coords[4],
      r: coords[5],
      stops: stops,
      transform: transform,
      extendStart: extStart,
      extendEnd: extEnd,
    );
  }

  void _drawRaster(
    VectorCanvas c,
    Object? shading,
    Affine toUser, [
    double? opacity,
  ]) {
    final r = PdfShadingRasterizer(
      doc,
      warn,
    ).rasterize(shading, c.transform.multiply(toUser), c.width, c.height);
    final inv = c.transform.invert();
    if (r == null || inv == null) return;
    c.drawImage(
      r.width,
      r.height,
      r.rgba,
      inv.multiply(Affine.translation(r.x.toDouble(), r.y.toDouble())),
      opacity: opacity ?? _gs.fillAlpha,
      blendMode: _gs.blend,
    );
  }

  void _shFill(Object? name, PdfScope scope) {
    _countPaint();
    if (name is! String) return;
    final sh = doc.dict(scope.resources?['Shading'])?[name];
    _rasterShading = null;
    final paint = _shadingPaint(sh, Affine.identity);
    final c = canvas;
    if (c == null) return;
    final raster = _rasterShading;
    if (paint == null && raster != null) {
      _composite(() => _drawRaster(c, raster.$1, raster.$2));
      return;
    }
    if (paint == null) return;
    final inv = c.transform.invert();
    if (inv == null) return;
    final path = VectorPath();
    final w = c.width.toDouble();
    final h = c.height.toDouble();
    final corners = [(0.0, 0.0), (w, 0.0), (w, h), (0.0, h)];
    for (var i = 0; i < 4; i++) {
      final (x, y) = inv.apply(corners[i].$1, corners[i].$2);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    path.close();
    _composite(
      () => c.fill(path, paint, opacity: _gs.fillAlpha, blendMode: _gs.blend),
    );
  }

  // ---- XObjects ---------------------------------------------------------

  void _doXObject(Object? name, PdfScope scope) {
    _countPaint();
    if (name is! String) return;
    final x = doc.resolve(doc.dict(scope.resources?['XObject'])?[name]);
    if (x is! PdfStream) return;
    switch (x.dict['Subtype']) {
      case 'Form':
        _form(x, scope);
      case 'Image':
        _image(x.dict, () => doc.decodeStream(x), scope);
      case 'PS':
        warn('PostScript XObjects');
    }
  }

  void _form(PdfStream x, PdfScope scope) {
    if (_formDepth > 24) return;
    final d = x.dict;
    if (canvas != null && _gs.softMask != null && d['Group'] == null) {
      // Non-group form under a soft mask: mask the whole form.
      _composite(() => _form(x, scope));
      return;
    }
    _save();
    final m = doc.numbers(d['Matrix']);
    if (m != null && m.length == 6) {
      _concat(Affine(m[0], m[1], m[2], m[3], m[4], m[5]));
    }
    final bbox = doc.numbers(d['BBox']);
    if (bbox != null && bbox.length == 4 && canvas != null) {
      final r = VectorPath()
        ..addRect(
          math.min(bbox[0], bbox[2]),
          math.min(bbox[1], bbox[3]),
          (bbox[2] - bbox[0]).abs(),
          (bbox[3] - bbox[1]).abs(),
        );
      canvas!.clip(r);
    }
    final group = doc.dict(d['Group']);
    final layer =
        group != null &&
        canvas != null &&
        (_gs.fillAlpha < 1 ||
            _gs.blend != BlendMode.normal ||
            _gs.softMask != null);
    if (layer) {
      final sm = _gs.softMask;
      VectorMask? mask;
      if (sm != null) mask = _maskFor(sm, canvas!);
      canvas!.beginLayer(
        opacity: _gs.fillAlpha,
        blendMode: _gs.blend,
        mask: mask,
      );
      _gs
        ..fillAlpha = 1
        ..strokeAlpha = 1
        ..blend = BlendMode.normal
        ..softMask = null;
    }
    final res = doc.dict(d['Resources']) ?? scope.resources;
    final savedPath = _path;
    _path = VectorPath();
    _formDepth++;
    try {
      _execute(doc.decodeStream(x).$1, PdfScope(res, _gs.ctm));
    } finally {
      _formDepth--;
      _path = savedPath;
      if (layer) canvas!.endLayer();
      _restore();
    }
  }

  void _inlineImage(PdfLexer lx, PdfScope scope) {
    final dict = <String, Object?>{};
    while (true) {
      final k = lx.parse(refs: false);
      if (k is PdfOp && k.name == 'ID') break;
      if (k is! String) continue;
      dict[_inlineKeys[k] ?? k] = _expandInline(lx.parse(refs: false));
    }
    var start = lx.pos;
    final b = lx.bytes;
    if (start < b.length && (b[start] == 0x20 || b[start] == 0x0a)) {
      start++;
    } else if (start < b.length && b[start] == 0x0d) {
      start++;
      if (start < b.length && b[start] == 0x0a) start++;
    }
    var end = -1;
    final filter = dict['Filter'];
    final hasFilter = filter != null && !(filter is List && filter.isEmpty);
    if (!hasFilter) {
      final w = doc.number(dict['Width'])?.toInt() ?? 0;
      final h = doc.number(dict['Height'])?.toInt() ?? 0;
      final mask = dict['ImageMask'] == true;
      final bpc = mask
          ? 1
          : (doc.number(dict['BitsPerComponent'])?.toInt() ?? 8);
      var comps = 1;
      if (!mask) {
        final cs = _imageColorSpace(dict, scope);
        comps = cs?.components ?? 1;
      }
      final len = ((w * comps * bpc + 7) ~/ 8) * h;
      if (start + len <= b.length) end = start + len;
    }
    if (end < 0) {
      end = b.length;
      for (var i = start; i + 1 < b.length; i++) {
        if (b[i] == 0x45 &&
            b[i + 1] == 0x49 &&
            (i == 0 || _ws(b[i - 1])) &&
            (i + 2 >= b.length || _ws(b[i + 2]))) {
          end = i;
          break;
        }
      }
    }
    final data = PdfStream(dict, Uint8List.sublistView(b, start, end));
    lx.pos = end;
    // Consume the EI keyword.
    final save = lx.pos;
    try {
      final t = lx.parse(refs: false);
      if (!(t is PdfOp && t.name == 'EI')) lx.pos = save;
    } on PdfEof {
      // end of stream
    }
    _image(dict, () => doc.decodeStream(data), scope);
  }

  static bool _ws(int c) =>
      c == 0x20 || c == 0x0a || c == 0x0d || c == 0x09 || c == 0x0c || c == 0;

  static const _inlineKeys = {
    'BPC': 'BitsPerComponent',
    'CS': 'ColorSpace',
    'D': 'Decode',
    'DP': 'DecodeParms',
    'F': 'Filter',
    'H': 'Height',
    'IM': 'ImageMask',
    'I': 'Interpolate',
    'W': 'Width',
  };

  static const _inlineNames = {
    'AHx': 'ASCIIHexDecode',
    'A85': 'ASCII85Decode',
    'LZW': 'LZWDecode',
    'Fl': 'FlateDecode',
    'RL': 'RunLengthDecode',
    'CCF': 'CCITTFaxDecode',
    'DCT': 'DCTDecode',
  };

  static Object? _expandInline(Object? v) {
    if (v is String) return _inlineNames[v] ?? v;
    if (v is List) return [for (final e in v) _expandInline(e)];
    return v;
  }

  PdfColorSpace? _imageColorSpace(Map<String, Object?> d, PdfScope scope) {
    final cs = d['ColorSpace'];
    if (cs == null) return null;
    return PdfColorSpace.from(doc, cs, scope.resources, warn);
  }

  void _image(
    Map<String, Object?> d,
    (Uint8List, String?) Function() decode,
    PdfScope scope,
  ) {
    final w = doc.number(d['Width'])?.toInt() ?? 0;
    final h = doc.number(d['Height'])?.toInt() ?? 0;
    if (w <= 0 || h <= 0 || w * h > (1 << 26)) return;
    final filters = doc.resolve(d['Filter']);
    final last = filters is List && filters.isNotEmpty
        ? doc.resolve(filters.last)
        : filters;
    if (last == 'JPXDecode') return warn('JPEG 2000 images');
    if (last == 'JBIG2Decode') return warn('JBIG2 images');
    final c = canvas;
    if (c == null) {
      if (d['ImageMask'] != true) _imageColorSpace(d, scope);
      if (d['SMask'] != null || d['Mask'] != null) {
        // validated at render time
      }
      return;
    }
    final (data, imageFilter) = decode();
    Uint8List? rgba;
    if (d['ImageMask'] == true) {
      rgba = _stencil(d, data, w, h);
    } else if (imageFilter == 'DCTDecode') {
      final size = _jpegSize(data);
      if (size == null || size.$1 * size.$2 > 1 << 26) {
        return warn('broken JPEG images');
      }
      final j = img.decodeJpg(data);
      if (j == null) return warn('broken JPEG images');
      final conv = j.convert(numChannels: 4, format: img.Format.uint8);
      if (conv.width != w || conv.height != h) {
        rgba = _resize(
          conv.getBytes(order: img.ChannelOrder.rgba),
          conv.width,
          conv.height,
          w,
          h,
        );
      } else {
        rgba = Uint8List.fromList(conv.getBytes(order: img.ChannelOrder.rgba));
      }
      final cs = _imageColorSpace(d, scope);
      if (cs != null && cs.components == 4 && j.numChannels == 4) {
        // Adobe CMYK JPEGs are usually inverted; image already converts.
      }
    } else if (imageFilter != null) {
      return warn('$imageFilter images');
    } else {
      final cs = _imageColorSpace(d, scope);
      if (cs == null) return;
      rgba = _samples(d, data, w, h, cs);
    }
    if (rgba == null) return;
    _applyMasks(d, rgba, w, h, data, scope);
    final pixels = rgba;
    _composite(
      () => c.drawImage(
        w,
        h,
        pixels,
        Affine(1 / w, 0, 0, -1 / h, 0, 1),
        opacity: _gs.fillAlpha,
        blendMode: _gs.blend,
      ),
    );
  }

  Uint8List? _stencil(Map<String, Object?> d, Uint8List data, int w, int h) {
    final paint = _fillPaint(PdfScope(null, Affine.identity));
    final color = paint is SolidPaint ? paint.color : VectorColor.black;
    final decode = doc.numbers(d['Decode']);
    final paintBit = decode != null && decode.isNotEmpty && decode[0] == 1
        ? 1
        : 0;
    final out = Uint8List(w * h * 4);
    final rowBytes = (w + 7) >> 3;
    final r = (color.red * 255).round();
    final g = (color.green * 255).round();
    final b = (color.blue * 255).round();
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final idx = y * rowBytes + (x >> 3);
        final bit = idx < data.length ? (data[idx] >> (7 - (x & 7))) & 1 : 1;
        final o = (y * w + x) * 4;
        if (bit == paintBit) {
          out[o] = r;
          out[o + 1] = g;
          out[o + 2] = b;
          out[o + 3] = 255;
        }
      }
    }
    return out;
  }

  /// Unpacks [bpc]-bit samples into a Float64List of decoded values per
  /// component, raw integers kept in [raw] when given.
  Float64List _unpack(
    Uint8List data,
    int w,
    int h,
    int comps,
    int bpc,
    List<double> decode, [
    Int32List? raw,
  ]) {
    final out = Float64List(w * h * comps);
    final rowBits = w * comps * bpc;
    final rowBytes = (rowBits + 7) >> 3;
    final maxV = (1 << bpc) - 1;
    final scale = [
      for (var c = 0; c < comps; c++)
        (decode[2 * c + 1] - decode[2 * c]) / maxV,
    ];
    var o = 0;
    for (var y = 0; y < h; y++) {
      final row = y * rowBytes;
      for (var i = 0; i < w * comps; i++) {
        int v;
        if (bpc == 8) {
          final k = row + i;
          v = k < data.length ? data[k] : 0;
        } else if (bpc == 16) {
          final k = row + 2 * i;
          v = k + 1 < data.length ? (data[k] << 8) | data[k + 1] : 0;
        } else {
          final bit = i * bpc;
          final k = row + (bit >> 3);
          final byte = k < data.length ? data[k] : 0;
          v = (byte >> (8 - bpc - (bit & 7))) & maxV;
        }
        final c = i % comps;
        if (raw != null) raw[o] = v;
        out[o++] = decode[2 * c] + v * scale[c];
      }
    }
    return out;
  }

  Int32List? _rawSamples;

  Uint8List? _samples(
    Map<String, Object?> d,
    Uint8List data,
    int w,
    int h,
    PdfColorSpace cs,
  ) {
    final bpc = doc.number(d['BitsPerComponent'])?.toInt() ?? 8;
    if (![1, 2, 4, 8, 16].contains(bpc)) return null;
    final comps = cs.components;
    if (comps == 0) return null;
    final decode = doc.numbers(d['Decode']) ?? cs.defaultDecode(bpc);
    if (decode.length < comps * 2) return null;
    final raw = Int32List(w * h * comps);
    final v = _unpack(data, w, h, comps, bpc, decode, raw);
    _rawSamples = raw;
    final out = Uint8List(w * h * 4);
    final cache = <int, VectorColor>{};
    final px = List<double>.filled(comps, 0);
    for (var i = 0; i < w * h; i++) {
      VectorColor col;
      if (comps == 1 && bpc <= 8) {
        col = cache[raw[i]] ??= cs.toRgb([v[i]]);
      } else {
        for (var c = 0; c < comps; c++) {
          px[c] = v[i * comps + c];
        }
        col = cs.toRgb(px);
      }
      final o = i * 4;
      out[o] = (col.red * 255).round();
      out[o + 1] = (col.green * 255).round();
      out[o + 2] = (col.blue * 255).round();
      out[o + 3] = 255;
    }
    return out;
  }

  void _applyMasks(
    Map<String, Object?> d,
    Uint8List rgba,
    int w,
    int h,
    Uint8List data,
    PdfScope scope,
  ) {
    final smask = doc.resolve(d['SMask']);
    final mask = doc.resolve(d['Mask']);
    if (smask is PdfStream) {
      final alpha = _maskAlpha(smask, w, h, soft: true);
      if (alpha != null) {
        for (var i = 0; i < w * h; i++) {
          rgba[i * 4 + 3] = (rgba[i * 4 + 3] * alpha[i]) ~/ 255;
        }
      }
    } else if (mask is PdfStream) {
      final alpha = _maskAlpha(mask, w, h, soft: false);
      if (alpha != null) {
        for (var i = 0; i < w * h; i++) {
          rgba[i * 4 + 3] = (rgba[i * 4 + 3] * alpha[i]) ~/ 255;
        }
      }
    } else if (mask is List && _rawSamples != null) {
      final ranges = [for (final v in mask) doc.number(v)?.toInt() ?? 0];
      final raw = _rawSamples!;
      final comps = ranges.length ~/ 2;
      if (comps > 0 && raw.length >= w * h * comps) {
        for (var i = 0; i < w * h; i++) {
          var inside = true;
          for (var c = 0; c < comps; c++) {
            final s = raw[i * comps + c];
            if (s < ranges[2 * c] || s > ranges[2 * c + 1]) {
              inside = false;
              break;
            }
          }
          if (inside) rgba[i * 4 + 3] = 0;
        }
      }
    }
    _rawSamples = null;
  }

  /// Alpha 0..255 per pixel of the [w] x [h] image from a mask image.
  Uint8List? _maskAlpha(PdfStream m, int w, int h, {required bool soft}) {
    final md = m.dict;
    final mw = doc.number(md['Width'])?.toInt() ?? 0;
    final mh = doc.number(md['Height'])?.toInt() ?? 0;
    if (mw <= 0 || mh <= 0 || mw * mh > (1 << 26)) return null;
    final (data, filter) = doc.decodeStream(m);
    Uint8List a;
    if (filter == 'DCTDecode') {
      final j = img.decodeJpg(data);
      if (j == null) return null;
      final g = j.convert(numChannels: 1, format: img.Format.uint8);
      a = Uint8List.fromList(g.getBytes());
    } else if (filter != null) {
      warn('$filter images');
      return null;
    } else {
      final bpc = soft ? doc.number(md['BitsPerComponent'])?.toInt() ?? 8 : 1;
      final decode =
          doc.numbers(md['Decode']) ?? (soft ? [0.0, 1.0] : [0.0, 1.0]);
      final v = _unpack(data, mw, mh, 1, bpc, decode);
      a = Uint8List(mw * mh);
      for (var i = 0; i < a.length; i++) {
        // Stencil /Mask: sample 1 masks out (after Decode).
        final x = soft ? v[i] : 1 - v[i];
        a[i] = (x.clamp(0, 1) * 255).round();
      }
    }
    if (mw == w && mh == h) return a;
    final out = Uint8List(w * h);
    for (var y = 0; y < h; y++) {
      final sy = (y * mh) ~/ h;
      for (var x = 0; x < w; x++) {
        out[y * w + x] = a[sy * mw + (x * mw) ~/ w];
      }
    }
    return out;
  }

  static Uint8List _resize(Uint8List src, int sw, int sh, int w, int h) {
    final out = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      final sy = (y * sh) ~/ h;
      for (var x = 0; x < w; x++) {
        final s = (sy * sw + (x * sw) ~/ w) * 4;
        final o = (y * w + x) * 4;
        for (var k = 0; k < 4; k++) {
          out[o + k] = src[s + k];
        }
      }
    }
    return out;
  }
}

@internal
final class PdfBudgetExceeded implements Exception {
  const PdfBudgetExceeded();
}
