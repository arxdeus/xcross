// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/font_glyph_font.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/pdf_encodings.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/pdf_objects.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';

/// The text state parameters that are part of the graphics state (q/Q).
@internal
final class PdfTextState {
  PdfTextState();

  PdfFont? font;
  double size = 0;
  double charSpacing = 0;
  double wordSpacing = 0;
  double hScale = 1;
  double leading = 0;
  int renderMode = 0;
  double rise = 0;

  PdfTextState copy() => PdfTextState()
    ..font = font
    ..size = size
    ..charSpacing = charSpacing
    ..wordSpacing = wordSpacing
    ..hScale = hScale
    ..leading = leading
    ..renderMode = renderMode
    ..rise = rise;
}

/// Font loaded from a PDF font dictionary. A Type 3 font has [charProcs],
/// other renderable fonts have [outlines].
@internal
final class PdfFont {
  PdfFont._(this.name);

  factory PdfFont.load(
    PdfDocument doc,
    Map<String, Object?> d,
    void Function(String feature) warn,
  ) {
    final subtype = doc.resolve(d['Subtype']);
    final name =
        (doc.resolve(d['BaseFont']) ??
                doc.resolve(d['Name']) ??
                (subtype == 'Type3' ? 'Type3' : 'unknown'))
            .toString();
    final f = PdfFont._(name);
    var info = d;
    if (subtype == 'Type0') {
      f.composite = true;
      final enc = doc.resolve(d['Encoding']);
      if (enc == 'Identity-H' || enc == 'Identity-V') {
        f.vertical = enc == 'Identity-V';
      } else if (enc is PdfStream) {
        f._cmap = PdfCharMap.parse(doc.decodeStream(enc).$1);
        f.vertical = doc.number(enc.dict['WMode']) == 1 || f._cmap!.vertical;
      } else {
        warn('font /$name CMap /$enc');
        return f;
      }
      final desc = doc.array(d['DescendantFonts']);
      if (desc == null || desc.isEmpty) return f;
      info = doc.dict(desc.first) ?? d;
      f.defaultWidth = (doc.number(info['DW']) ?? 1000) / 1000;
      f._cidWidths(doc, info['W']);
      final dw2 = doc.numbers(info['DW2']);
      if (dw2 != null && dw2.length >= 2) {
        f
          ..defaultVy = dw2[0] / 1000
          ..defaultW1 = dw2[1] / 1000;
      }
      f._cidVertical(doc, info['W2']);
      final cidMap = doc.resolve(info['CIDToGIDMap']);
      if (cidMap is PdfStream) f._cidToGid = doc.decodeStream(cidMap).$1;
    }
    final descriptor = doc.dict(info['FontDescriptor']);
    final file = doc.resolve(
      descriptor?['FontFile2'] ??
          descriptor?['FontFile3'] ??
          descriptor?['FontFile'],
    );
    if (subtype == 'Type3') {
      f
        ..charProcs = doc.dict(d['CharProcs'])
        ..resources = doc.dict(d['Resources']);
      final m = doc.numbers(d['FontMatrix']);
      if (m != null && m.length == 6) {
        f.matrix = Affine(m[0], m[1], m[2], m[3], m[4], m[5]);
      }
    } else if (file is PdfStream) {
      try {
        f.outlines = GlyphFont.parse(doc.decodeStream(file).$1);
        f.matrix = f.outlines!.fontMatrix;
      } on Object {
        warn('font /$name (unusable embedded outlines)');
      }
    } else {
      warn('non-embedded font /$name');
    }
    if (!f.composite) {
      final first = (doc.number(d['FirstChar']) ?? 0).toInt();
      final ws = doc.numbers(d['Widths']);
      final factor = subtype == 'Type3' ? f.matrix.a : 0.001;
      if (ws != null) {
        for (var i = 0; i < ws.length; i++) {
          f._widths[first + i] = ws[i] * factor;
        }
      }
      f.defaultWidth = (doc.number(descriptor?['MissingWidth']) ?? 0) * factor;
      f._loadEncoding(doc, d['Encoding']);
    }
    return f;
  }

  final String name;
  GlyphFont? outlines;
  Map<String, Object?>? charProcs;
  Map<String, Object?>? resources;
  Affine matrix = const Affine.scaling(0.001);
  bool composite = false;
  bool vertical = false;
  double defaultWidth = 0;
  double defaultVy = 0.88;
  double defaultW1 = -1;
  final _widths = <int, double>{};
  final _vmetrics = <int, (double, double, double)>{};
  Uint8List? _cidToGid;
  PdfCharMap? _cmap;
  final _names = <int, String>{};
  final _gids = <int, int>{};
  final _paths = <int, VectorPath>{};

  void _cidWidths(PdfDocument doc, Object? o) {
    final ws = doc.array(o);
    if (ws == null) return;
    var i = 0;
    while (i + 1 < ws.length) {
      final start = doc.number(ws[i++])?.toInt();
      final next = doc.resolve(ws[i++]);
      if (start == null) continue;
      if (next is List) {
        for (var j = 0; j < next.length; j++) {
          _widths[start + j] = (doc.number(next[j]) ?? 1000) / 1000;
        }
      } else if (next is int && i < ws.length) {
        final width = (doc.number(ws[i++]) ?? 1000) / 1000;
        for (var cid = start; cid <= next && cid <= 0xffff; cid++) {
          _widths[cid] = width;
        }
      }
    }
  }

  void _cidVertical(PdfDocument doc, Object? o) {
    final ws = doc.array(o);
    if (ws == null) return;
    var i = 0;
    while (i + 1 < ws.length) {
      final start = doc.number(ws[i++])?.toInt();
      final next = doc.resolve(ws[i++]);
      if (start == null) continue;
      if (next is List) {
        for (var j = 0; j + 2 < next.length; j += 3) {
          _vmetrics[start + j ~/ 3] = (
            (doc.number(next[j]) ?? -1000) / 1000,
            (doc.number(next[j + 1]) ?? 0) / 1000,
            (doc.number(next[j + 2]) ?? 880) / 1000,
          );
        }
      } else if (next is int && i + 2 < ws.length) {
        final metrics = (
          (doc.number(ws[i++]) ?? -1000) / 1000,
          (doc.number(ws[i++]) ?? 0) / 1000,
          (doc.number(ws[i++]) ?? 880) / 1000,
        );
        for (var cid = start; cid <= next && cid <= 0xffff; cid++) {
          _vmetrics[cid] = metrics;
        }
      }
    }
  }

  void _loadEncoding(PdfDocument doc, Object? encObj) {
    final enc = doc.resolve(encObj);
    String? base;
    List<Object?>? diffs;
    if (enc is String) {
      base = enc;
    } else if (enc is Map<String, Object?>) {
      base = doc.resolve(enc['BaseEncoding'])?.toString();
      diffs = doc.array(enc['Differences']);
    }
    final builtin = outlines?.builtinEncoding;
    final names = base == null && builtin != null
        ? builtin
        : pdfEncodingNames[base ??
              (name.endsWith('Symbol')
                  ? 'SymbolEncoding'
                  : name.endsWith('ZapfDingbats')
                  ? 'ZapfDingbatsEncoding'
                  : 'StandardEncoding')];
    if (names != null) {
      for (var i = 0; i < names.length; i++) {
        final n = names[i];
        if (n != null && n != '.' && n != '.notdef') _names[i] = n;
      }
    }
    if (diffs != null) {
      var code = 0;
      for (final entry in diffs) {
        final e = doc.resolve(entry);
        if (e is int) {
          code = e;
        } else if (e is String) {
          _names[code++] = e;
        }
      }
    }
  }

  /// Returns (CID or simple code, true for the one-byte space code).
  Iterable<(int, bool)> codes(Uint8List bytes) sync* {
    if (!composite) {
      for (final b in bytes) {
        yield (b, b == 32);
      }
    } else if (_cmap != null) {
      yield* _cmap!.decode(bytes);
    } else {
      for (var i = 0; i + 1 < bytes.length; i += 2) {
        yield ((bytes[i] << 8) | bytes[i + 1], false);
      }
    }
  }

  int gid(int code) => _gids[code] ??= _findGid(code);

  int _findGid(int code) {
    final font = outlines;
    if (font == null) return 0;
    if (composite) {
      final map = _cidToGid;
      if (map == null) return font.glyphForCid(code) ?? 0;
      final i = code * 2;
      return i + 1 < map.length ? (map[i] << 8) | map[i + 1] : 0;
    }
    final name = _names[code];
    if (name != null) {
      final byName = font.glyphForName(name);
      if (byName != null) return byName;
      final u = _unicode(name);
      if (u != null) {
        final byUnicode = font.glyphForUnicode(u);
        if (byUnicode != null) return byUnicode;
      }
    }
    return font.glyphForCharCode(code) ?? font.glyphForUnicode(code) ?? 0;
  }

  static int? _unicode(String name) {
    final base = name.split('.').first;
    final u = pdfGlyphUnicode[base];
    if (u != null) return u;
    if (base.startsWith('uni') && base.length >= 7) {
      return int.tryParse(base.substring(3, 7), radix: 16);
    }
    if (base.startsWith('u') && base.length >= 5 && base.length <= 7) {
      return int.tryParse(base.substring(1), radix: 16);
    }
    return null;
  }

  double width(int code) {
    final w = _widths[code];
    if (w != null) return w;
    if (!composite && defaultWidth == 0 && outlines != null) {
      try {
        return outlines!.advanceWidth(gid(code)) * matrix.a;
      } on Object {
        return defaultWidth;
      }
    }
    return defaultWidth;
  }

  /// Vertical displacement w1, origin vx, vy in text space (1 unit = em).
  (double, double, double) verticalMetrics(int cid) =>
      _vmetrics[cid] ?? (defaultW1, width(cid) / 2, defaultVy);

  VectorPath? path(int code) {
    final f = outlines;
    if (f == null) return null;
    final id = gid(code);
    return _paths[id] ??= _safePath(f, id);
  }

  /// A corrupt glyph program yields an empty glyph, not a failed page.
  static VectorPath _safePath(GlyphFont f, int id) {
    try {
      return f.glyphPath(id);
    } on Object {
      return VectorPath();
    }
  }

  PdfStream? proc(PdfDocument doc, int code) {
    final p = doc.resolve(charProcs?[_names[code]]);
    return p is PdfStream ? p : null;
  }
}

/// Character code to CID map, for embedded encoding CMap streams.
@internal
final class PdfCharMap {
  PdfCharMap._();

  factory PdfCharMap.parse(Uint8List bytes) {
    final cm = PdfCharMap._();
    final lx = PdfLexer(bytes);
    final operands = <Object?>[];
    var section = '';
    var count = 0;
    while (!lx.atEnd) {
      final o = lx.parse(refs: false);
      if (o is PdfOp) {
        final op = o.name;
        if (op.startsWith('begin') && op.endsWith('range') ||
            op == 'begincidchar') {
          section = op;
          count = 0;
        } else if (op.startsWith('end')) {
          section = '';
        } else if (op == 'def' &&
            operands.lastOrNull == 1 &&
            operands.contains('WMode')) {
          cm.vertical = true;
        }
        operands.clear();
      } else if (section.isNotEmpty) {
        operands.add(o);
        final group = section == 'begincidrange' ? 3 : 2;
        if (operands.length == group) {
          final a = operands[0];
          final b = operands[1];
          if (a is PdfString) {
            final lo = _integer(a.bytes);
            if (section == 'begincodespacerange' && b is PdfString) {
              cm._spaces.add((a.bytes.length, lo, _integer(b.bytes)));
            } else if (section == 'begincidchar' && b is int) {
              cm._mapping[(a.bytes.length, lo)] = b;
            } else if (section == 'begincidrange' &&
                b is PdfString &&
                operands[2] is int) {
              final hi = _integer(b.bytes);
              final base = operands[2]! as int;
              for (var c = lo; c <= hi && c - lo < 65536; c++) {
                cm._mapping[(a.bytes.length, c)] = base + c - lo;
              }
            }
          }
          operands.clear();
          count++;
          if (count > 65536) break;
        }
      } else {
        operands.add(o);
      }
    }
    return cm;
  }

  bool vertical = false;
  final _spaces = <(int, int, int)>[];
  final _mapping = <(int, int), int>{};

  static int _integer(Uint8List bytes) {
    var v = 0;
    for (final b in bytes) {
      v = (v << 8) | b;
    }
    return v;
  }

  Iterable<(int, bool)> decode(Uint8List bytes) sync* {
    var i = 0;
    while (i < bytes.length) {
      var code = 0;
      var len = 0;
      var matched = false;
      while (i + len < bytes.length && len < 4) {
        code = (code << 8) | bytes[i + len++];
        if (_spaces.any((s) => s.$1 == len && code >= s.$2 && code <= s.$3) ||
            _spaces.isEmpty && _mapping.containsKey((len, code))) {
          matched = true;
          break;
        }
      }
      yield (_mapping[(len, code)] ?? 0, matched && len == 1 && code == 32);
      i += len;
    }
  }
}
