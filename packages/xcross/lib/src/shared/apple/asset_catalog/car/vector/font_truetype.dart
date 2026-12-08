// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/font_cff.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/font_glyph_font.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';

/// An sfnt font: TrueType outlines (`glyf`/`loca`) or OpenType CFF.
@internal
final class SfntFont extends GlyphFont {
  SfntFont._(this._bytes, this._tables);

  factory SfntFont.parse(Uint8List bytes) {
    var start = 0;
    final r = FontReader(bytes);
    if (String.fromCharCodes(bytes.sublist(0, 4)) == 'ttcf') {
      r.pos = 12;
      start = r.u32();
    }
    r
      ..pos = start + 4
      ..u16();
    r.pos = start + 4;
    final numTables = r.u16();
    r.pos = start + 12;
    final tables = <String, (int, int)>{};
    for (var i = 0; i < numTables; i++) {
      final tag = String.fromCharCodes(bytes.sublist(r.pos, r.pos + 4));
      r.pos += 8;
      final offset = r.u32();
      final length = r.u32();
      if (offset + length <= bytes.length) tables[tag] = (offset, length);
    }
    return SfntFont._(bytes, tables).._init();
  }

  final Uint8List _bytes;
  final Map<String, (int, int)> _tables;
  int _unitsPerEm = 1000;
  int _numGlyphs = 0;
  bool _longLoca = false;
  int _numHMetrics = 0;
  CffFont? _cff;
  Map<int, int> _unicode = const {};
  Map<int, int> _symbol = const {};
  Map<int, int> _mac = const {};
  Map<String, int> _names = const {};

  FontReader? _table(String tag) {
    final t = _tables[tag];
    return t == null ? null : FontReader(_bytes, t.$1);
  }

  void _init() {
    final head = _table('head');
    if (head != null) {
      head.pos += 18;
      final upem = head.u16();
      if (upem > 0) _unitsPerEm = upem;
      head.pos += 30;
      _longLoca = head.i16() == 1;
    }
    final maxp = _table('maxp');
    if (maxp != null) {
      maxp.pos += 4;
      _numGlyphs = maxp.u16();
    }
    final hhea = _table('hhea');
    if (hhea != null) {
      hhea.pos += 34;
      _numHMetrics = hhea.u16();
    }
    final cff = _tables['CFF '];
    if (cff != null) {
      _cff = CffFont.parse(
        Uint8List.sublistView(_bytes, cff.$1, cff.$1 + cff.$2),
      );
      if (_numGlyphs == 0) _numGlyphs = _cff!.glyphCount;
    } else if (_tables['glyf'] == null || _tables['loca'] == null) {
      throw const FormatException('sfnt font without glyf or CFF outlines');
    }
    _readCmap();
    _readPost();
  }

  void _readCmap() {
    final cmap = _table('cmap');
    if (cmap == null) return;
    final base = cmap.pos;
    cmap.u16();
    final n = cmap.u16();
    Map<int, int>? uni;
    var uniRank = 0;
    for (var i = 0; i < n; i++) {
      final platform = cmap.u16();
      final encoding = cmap.u16();
      final offset = cmap.u32();
      Map<int, int> read() {
        try {
          return _readSubtable(base + offset);
        } on FormatException {
          return const {};
        }
      }

      final rank = switch ((platform, encoding)) {
        (3, 10) => 4,
        (0, 4) || (0, 6) => 3,
        (3, 1) => 2,
        (0, _) => 1,
        _ => 0,
      };
      if (rank > uniRank) {
        uniRank = rank;
        uni = read();
      } else if (platform == 3 && encoding == 0) {
        _symbol = read();
      } else if (platform == 1 && encoding == 0) {
        _mac = read();
      }
    }
    _unicode = uni ?? const {};
  }

  Map<int, int> _readSubtable(int at) {
    final r = FontReader(_bytes, at);
    final format = r.u16();
    final map = <int, int>{};
    switch (format) {
      case 0:
        r.pos += 4;
        for (var c = 0; c < 256; c++) {
          map[c] = r.u8();
        }
      case 4:
        r.pos += 4;
        final segX2 = r.u16();
        final seg = segX2 ~/ 2;
        r.pos += 6;
        final ends = r.pos;
        final starts = ends + segX2 + 2;
        final deltas = starts + segX2;
        final ranges = deltas + segX2;
        for (var s = 0; s < seg; s++) {
          final end = FontReader(_bytes, ends + s * 2).u16();
          final start = FontReader(_bytes, starts + s * 2).u16();
          final delta = FontReader(_bytes, deltas + s * 2).u16();
          final rangeAt = ranges + s * 2;
          final range = FontReader(_bytes, rangeAt).u16();
          if (start > end) continue;
          for (var c = start; c <= end && c != 0xFFFF; c++) {
            int g;
            if (range == 0) {
              g = (c + delta) & 0xFFFF;
            } else {
              final at = rangeAt + range + (c - start) * 2;
              if (at + 2 > _bytes.length) continue;
              g = FontReader(_bytes, at).u16();
              if (g != 0) g = (g + delta) & 0xFFFF;
            }
            if (g != 0) map[c] = g;
          }
        }
      case 6:
        r.pos += 4;
        final first = r.u16();
        final count = r.u16();
        for (var i = 0; i < count; i++) {
          final g = r.u16();
          if (g != 0) map[first + i] = g;
        }
      case 12:
        r.pos += 10;
        final groups = r.u32();
        for (var i = 0; i < groups; i++) {
          final start = r.u32();
          final end = r.u32();
          final g = r.u32();
          if (end - start > 0x10FFFF) continue;
          for (var c = start; c <= end; c++) {
            map[c] = g + c - start;
          }
        }
    }
    return map;
  }

  void _readPost() {
    final post = _table('post');
    if (post == null) return;
    final version = post.u32();
    if (version != 0x00020000) return;
    post.pos += 28;
    final n = post.u16();
    final indices = [for (var i = 0; i < n; i++) post.u16()];
    final custom = <String>[];
    while (post.pos < _bytes.length && custom.length < 65536) {
      final len = post.u8();
      if (post.pos + len > _bytes.length) break;
      custom.add(String.fromCharCodes(_bytes, post.pos, post.pos + len));
      post.pos += len;
      if (custom.length >= n) break;
    }
    final names = <String, int>{};
    for (var g = 0; g < n; g++) {
      final idx = indices[g];
      final name = idx < 258
          ? (idx < macGlyphNames.length ? macGlyphNames[idx] : null)
          : (idx - 258 < custom.length ? custom[idx - 258] : null);
      if (name != null) names.putIfAbsent(name, () => g);
    }
    _names = names;
  }

  @override
  Affine get fontMatrix => _cff?.fontMatrix ?? Affine.scaling(1 / _unitsPerEm);

  @override
  int get glyphCount => _numGlyphs;

  @override
  double advanceWidth(int gid) {
    final hmtx = _table('hmtx');
    if (hmtx == null || _numHMetrics == 0) {
      return _cff?.advanceWidth(gid) ?? 0;
    }
    final i = gid < _numHMetrics ? gid : _numHMetrics - 1;
    hmtx.pos += i * 4;
    return hmtx.u16().toDouble();
  }

  @override
  int? glyphForUnicode(int codePoint) => _unicode[codePoint];

  @override
  int? glyphForCharCode(int code) {
    final s = _symbol;
    if (s.isNotEmpty) {
      for (final c in [code, 0xF000 | code, 0xF100 | code, 0xF200 | code]) {
        final g = s[c];
        if (g != null) return g;
      }
    }
    return _mac[code] ?? _cff?.glyphForCharCode(code);
  }

  @override
  int? glyphForName(String name) => _names[name] ?? _cff?.glyphForName(name);

  @override
  int? glyphForCid(int cid) => _cff?.glyphForCid(cid) ?? super.glyphForCid(cid);

  @override
  VectorPath glyphPath(int gid) {
    final cff = _cff;
    if (cff != null) return cff.glyphPath(gid);
    final path = VectorPath();
    _glyf(gid, path, Affine.identity, 0);
    return path;
  }

  (int, int)? _glyphRange(int gid) {
    if (gid < 0 || gid >= _numGlyphs) return null;
    final loca = _table('loca')!;
    int start;
    int end;
    if (_longLoca) {
      loca.pos += gid * 4;
      start = loca.u32();
      end = loca.u32();
    } else {
      loca.pos += gid * 2;
      start = loca.u16() * 2;
      end = loca.u16() * 2;
    }
    final (glyf, len) = _tables['glyf']!;
    if (end <= start || end > len) return null;
    return (glyf + start, glyf + end);
  }

  void _glyf(int gid, VectorPath path, Affine m, int depth) {
    if (depth > 8) return;
    final range = _glyphRange(gid);
    if (range == null) return;
    final r = FontReader(_bytes, range.$1);
    final contours = r.i16();
    r.pos += 8;
    if (contours >= 0) {
      _simple(r, contours, path, m);
    } else {
      _composite(r, path, m, depth);
    }
  }

  void _simple(FontReader r, int contours, VectorPath path, Affine m) {
    final ends = [for (var i = 0; i < contours; i++) r.u16()];
    if (ends.isEmpty) return;
    final n = ends.last + 1;
    final instructionCount = r.u16();
    r.pos += instructionCount;
    final flags = Uint8List(n);
    for (var i = 0; i < n;) {
      final f = r.u8();
      flags[i++] = f;
      if (f & 8 != 0) {
        var repeat = r.u8();
        while (repeat-- > 0 && i < n) {
          flags[i++] = f;
        }
      }
    }
    final xs = Float64List(n);
    final ys = Float64List(n);
    var v = 0;
    for (var i = 0; i < n; i++) {
      final f = flags[i];
      if (f & 2 != 0) {
        final d = r.u8();
        v += f & 16 != 0 ? d : -d;
      } else if (f & 16 == 0) {
        v += r.i16();
      }
      xs[i] = v.toDouble();
    }
    v = 0;
    for (var i = 0; i < n; i++) {
      final f = flags[i];
      if (f & 4 != 0) {
        final d = r.u8();
        v += f & 32 != 0 ? d : -d;
      } else if (f & 32 == 0) {
        v += r.i16();
      }
      ys[i] = v.toDouble();
    }
    for (var i = 0; i < n; i++) {
      final (x, y) = m.apply(xs[i], ys[i]);
      xs[i] = x;
      ys[i] = y;
    }
    var first = 0;
    for (final end in ends) {
      if (end >= n || end < first) break;
      _contour(path, xs, ys, flags, first, end);
      first = end + 1;
    }
  }

  static void _contour(
    VectorPath path,
    Float64List xs,
    Float64List ys,
    Uint8List flags,
    int first,
    int last,
  ) {
    final count = last - first + 1;
    if (count < 2) return;
    bool on(int i) => flags[first + i % count] & 1 != 0;
    double x(int i) => xs[first + i % count];
    double y(int i) => ys[first + i % count];
    // Start at an on-curve point, or the midpoint of two off-curve points.
    var s = 0;
    while (s < count && !on(s)) {
      s++;
    }
    double sx;
    double sy;
    if (s == count) {
      sx = (x(0) + x(1)) / 2;
      sy = (y(0) + y(1)) / 2;
      s = 0;
    } else {
      sx = x(s);
      sy = y(s);
      s++;
    }
    path.moveTo(sx, sy);
    double? cx;
    double? cy;
    for (var k = 0; k < count; k++) {
      final i = s + k;
      final px = x(i);
      final py = y(i);
      final isLast = k == count - 1 && on(i) && px == sx && py == sy;
      if (on(i)) {
        if (cx != null) {
          path.quadTo(cx, cy!, px, py);
          cx = null;
        } else if (!isLast) {
          path.lineTo(px, py);
        }
      } else {
        if (cx != null) {
          final mx = (cx + px) / 2;
          final my = (cy! + py) / 2;
          path.quadTo(cx, cy, mx, my);
        }
        cx = px;
        cy = py;
      }
    }
    if (cx != null) path.quadTo(cx, cy!, sx, sy);
    path.close();
  }

  void _composite(FontReader r, VectorPath path, Affine m, int depth) {
    for (;;) {
      final flags = r.u16();
      final gid = r.u16();
      double dx;
      double dy;
      if (flags & 1 != 0) {
        dx = r.i16().toDouble();
        dy = r.i16().toDouble();
      } else {
        dx = r.u8().toSigned(8).toDouble();
        dy = r.u8().toSigned(8).toDouble();
      }
      // Point matching (ARGS_ARE_XY_VALUES unset) is not supported.
      if (flags & 2 == 0) {
        dx = 0;
        dy = 0;
      }
      double f2() => r.i16() / 16384;
      var a = 1.0;
      var b = 0.0;
      var c = 0.0;
      var d = 1.0;
      if (flags & 8 != 0) {
        a = d = f2();
      } else if (flags & 0x40 != 0) {
        a = f2();
        d = f2();
      } else if (flags & 0x80 != 0) {
        a = f2();
        b = f2();
        c = f2();
        d = f2();
      }
      final child = m.multiply(Affine(a, b, c, d, dx, dy));
      final save = r.pos;
      _glyf(gid, path, child, depth + 1);
      r.pos = save;
      if (flags & 0x20 == 0) break;
    }
  }
}

/// The 258 standard Macintosh glyph names of `post` format 1/2.
@internal
const List<String> macGlyphNames = [
  '.notdef',
  '.null',
  'nonmarkingreturn',
  'space',
  'exclam',
  'quotedbl',
  'numbersign',
  'dollar',
  'percent',
  'ampersand',
  'quotesingle',
  'parenleft',
  'parenright',
  'asterisk',
  'plus',
  'comma',
  'hyphen',
  'period',
  'slash',
  'zero',
  'one',
  'two',
  'three',
  'four',
  'five',
  'six',
  'seven',
  'eight',
  'nine',
  'colon',
  'semicolon',
  'less',
  'equal',
  'greater',
  'question',
  'at',
  'A',
  'B',
  'C',
  'D',
  'E',
  'F',
  'G',
  'H',
  'I',
  'J',
  'K',
  'L',
  'M',
  'N',
  'O',
  'P',
  'Q',
  'R',
  'S',
  'T',
  'U',
  'V',
  'W',
  'X',
  'Y',
  'Z',
  'bracketleft',
  'backslash',
  'bracketright',
  'asciicircum',
  'underscore',
  'grave',
  'a',
  'b',
  'c',
  'd',
  'e',
  'f',
  'g',
  'h',
  'i',
  'j',
  'k',
  'l',
  'm',
  'n',
  'o',
  'p',
  'q',
  'r',
  's',
  't',
  'u',
  'v',
  'w',
  'x',
  'y',
  'z',
  'braceleft',
  'bar',
  'braceright',
  'asciitilde',
  'Adieresis',
  'Aring',
  'Ccedilla',
  'Eacute',
  'Ntilde',
  'Odieresis',
  'Udieresis',
  'aacute',
  'agrave',
  'acircumflex',
  'adieresis',
  'atilde',
  'aring',
  'ccedilla',
  'eacute',
  'egrave',
  'ecircumflex',
  'edieresis',
  'iacute',
  'igrave',
  'icircumflex',
  'idieresis',
  'ntilde',
  'oacute',
  'ograve',
  'ocircumflex',
  'odieresis',
  'otilde',
  'uacute',
  'ugrave',
  'ucircumflex',
  'udieresis',
  'dagger',
  'degree',
  'cent',
  'sterling',
  'section',
  'bullet',
  'paragraph',
  'germandbls',
  'registered',
  'copyright',
  'trademark',
  'acute',
  'dieresis',
  'notequal',
  'AE',
  'Oslash',
  'infinity',
  'plusminus',
  'lessequal',
  'greaterequal',
  'yen',
  'mu',
  'partialdiff',
  'summation',
  'product',
  'pi',
  'integral',
  'ordfeminine',
  'ordmasculine',
  'Omega',
  'ae',
  'oslash',
  'questiondown',
  'exclamdown',
  'logicalnot',
  'radical',
  'florin',
  'approxequal',
  'Delta',
  'guillemotleft',
  'guillemotright',
  'ellipsis',
  'nonbreakingspace',
  'Agrave',
  'Atilde',
  'Otilde',
  'OE',
  'oe',
  'endash',
  'emdash',
  'quotedblleft',
  'quotedblright',
  'quoteleft',
  'quoteright',
  'divide',
  'lozenge',
  'ydieresis',
  'Ydieresis',
  'fraction',
  'currency',
  'guilsinglleft',
  'guilsinglright',
  'fi',
  'fl',
  'daggerdbl',
  'periodcentered',
  'quotesinglbase',
  'quotedblbase',
  'perthousand',
  'Acircumflex',
  'Ecircumflex',
  'Aacute',
  'Edieresis',
  'Egrave',
  'Iacute',
  'Icircumflex',
  'Idieresis',
  'Igrave',
  'Oacute',
  'Ocircumflex',
  'apple',
  'Ograve',
  'Uacute',
  'Ucircumflex',
  'Ugrave',
  'dotlessi',
  'circumflex',
  'tilde',
  'macron',
  'breve',
  'dotaccent',
  'ring',
  'cedilla',
  'hungarumlaut',
  'ogonek',
  'caron',
  'Lslash',
  'lslash',
  'Scaron',
  'scaron',
  'Zcaron',
  'zcaron',
  'brokenbar',
  'Eth',
  'eth',
  'Yacute',
  'yacute',
  'Thorn',
  'thorn',
  'minus',
  'multiply',
  'onesuperior',
  'twosuperior',
  'threesuperior',
  'onehalf',
  'onequarter',
  'threequarters',
  'franc',
  'Gbreve',
  'gbreve',
  'Idotaccent',
  'Scedilla',
  'scedilla',
  'Cacute',
  'cacute',
  'Ccaron',
  'ccaron',
  'dcroat',
];
