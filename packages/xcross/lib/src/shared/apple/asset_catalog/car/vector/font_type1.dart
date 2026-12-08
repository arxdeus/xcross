// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/font_cff.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/font_glyph_font.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';

/// A Type 1 font program (PFA or PFB, PDF FontFile).
@internal
final class Type1Font extends GlyphFont {
  Type1Font._();

  static Type1Font parse(Uint8List bytes) {
    final (clear, encrypted) = _split(bytes);
    final font = Type1Font._().._parseClear(latin1.decode(clear));
    font._parsePrivate(_decrypt(encrypted, 55665, 4));
    if (font._glyphs.isEmpty) {
      throw const FormatException('Type 1 font without CharStrings');
    }
    return font;
  }

  Affine _fontMatrix = const Affine(0.001, 0, 0, 0.001, 0, 0);
  List<String?>? _encoding;
  final List<Uint8List> _subrs = [];
  final List<String> _names = [];
  final List<Uint8List> _glyphs = [];
  final Map<String, int> _byName = {};
  final Map<int, double> _widths = {};

  static (Uint8List, Uint8List) _split(Uint8List bytes) {
    if (bytes[0] == 0x80) {
      final clear = BytesBuilder(copy: false);
      final binary = BytesBuilder(copy: false);
      var pos = 0;
      var seenBinary = false;
      while (pos + 6 <= bytes.length && bytes[pos] == 0x80) {
        final type = bytes[pos + 1];
        if (type == 3) break;
        final len =
            bytes[pos + 2] |
            (bytes[pos + 3] << 8) |
            (bytes[pos + 4] << 16) |
            (bytes[pos + 5] << 24);
        pos += 6;
        final end = (pos + len).clamp(0, bytes.length);
        final seg = Uint8List.sublistView(bytes, pos, end);
        if (type == 2) {
          binary.add(seg);
          seenBinary = true;
        } else if (!seenBinary) {
          clear.add(seg);
        }
        pos = end;
      }
      final c = clear.takeBytes();
      final b = binary.takeBytes();
      if (b.isNotEmpty) return (c, b);
      return _split(c);
    }
    final text = latin1.decode(bytes);
    final at = text.indexOf('eexec');
    if (at < 0) throw const FormatException('Type 1 font without eexec');
    var p = at + 5;
    while (p < bytes.length &&
        (bytes[p] == 13 || bytes[p] == 10 || bytes[p] == 32 || bytes[p] == 9)) {
      p++;
    }
    final clear = Uint8List.sublistView(bytes, 0, at);
    bool hex(int c) =>
        (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102);
    final isHex =
        p + 4 <= bytes.length &&
        hex(bytes[p]) &&
        hex(bytes[p + 1]) &&
        hex(bytes[p + 2]) &&
        hex(bytes[p + 3]);
    if (!isHex) return (clear, Uint8List.sublistView(bytes, p));
    final out = BytesBuilder();
    int? hi;
    for (var i = p; i < bytes.length; i++) {
      final c = bytes[i];
      if (c <= 32) continue;
      if (!hex(c)) break;
      final v = c <= 57 ? c - 48 : (c | 32) - 87;
      if (hi == null) {
        hi = v;
      } else {
        out.addByte(hi * 16 + v);
        hi = null;
      }
    }
    return (clear, out.takeBytes());
  }

  static Uint8List _decrypt(Uint8List data, int key, int skip) {
    var r = key;
    final out = Uint8List(data.length);
    for (var i = 0; i < data.length; i++) {
      final c = data[i];
      out[i] = c ^ (r >> 8);
      r = ((c + r) * 52845 + 22719) & 0xFFFF;
    }
    return skip >= out.length ? Uint8List(0) : Uint8List.sublistView(out, skip);
  }

  void _parseClear(String text) {
    final fm = RegExp(r'/FontMatrix\s*[\[{]([^\]}]*)[\]}]').firstMatch(text);
    if (fm != null) {
      final v = fm
          .group(1)!
          .trim()
          .split(RegExp(r'\s+'))
          .map(double.tryParse)
          .toList();
      if (v.length == 6 && v.every((e) => e != null)) {
        _fontMatrix = Affine(v[0]!, v[1]!, v[2]!, v[3]!, v[4]!, v[5]!);
      }
    }
    final enc = text.indexOf('/Encoding');
    if (enc < 0) return;
    final after = text.substring(enc + 9);
    if (after.trimLeft().startsWith('StandardEncoding')) {
      _encoding = List<String?>.generate(256, (c) {
        final sid = standardEncodingSids[c];
        return sid == 0 ? null : cffStandardStrings[sid];
      });
      return;
    }
    final end = after.indexOf(RegExp(r'\b(readonly\s+)?def\b'));
    final body = end < 0 ? after : after.substring(0, end);
    final list = List<String?>.filled(256, null);
    for (final m in RegExp(r'dup\s+(\d+)\s*/(\S+?)\s+put').allMatches(body)) {
      final code = int.parse(m.group(1)!);
      if (code < 256) list[code] = m.group(2);
    }
    _encoding = list;
  }

  void _parsePrivate(Uint8List data) {
    final text = latin1.decode(data);
    final lenIVMatch = RegExp(r'/lenIV\s+(-?\d+)').firstMatch(text);
    final lenIV = lenIVMatch == null ? 4 : int.parse(lenIVMatch.group(1)!);
    final entry = RegExp(
      r'(?:dup\s+(\d+)|/([^\s/\[\]{}()<>]+))\s+(\d+)\s+(?:RD|-\|)\s',
    );
    final charStringsAt = text.indexOf('/CharStrings');
    var cursor = 0;
    final subrs = <int, Uint8List>{};
    final glyphs = <String, Uint8List>{};
    final order = <String>[];
    while (cursor < text.length) {
      final m = entry.allMatches(text, cursor).firstOrNull;
      if (m == null) break;
      final len = int.parse(m.group(3)!);
      final start = m.end;
      final end = start + len;
      if (end > data.length) break;
      final raw = Uint8List.sublistView(data, start, end);
      final plain = lenIV < 0 ? raw : _decrypt(raw, 4330, lenIV);
      if (m.group(1) != null && (charStringsAt < 0 || start < charStringsAt)) {
        subrs[int.parse(m.group(1)!)] = plain;
      } else if (m.group(2) != null &&
          (charStringsAt < 0 || start > charStringsAt)) {
        final name = m.group(2)!;
        if (!glyphs.containsKey(name)) order.add(name);
        glyphs[name] = plain;
      }
      cursor = end;
    }
    if (subrs.isNotEmpty) {
      final maxIndex = subrs.keys.reduce((a, b) => a > b ? a : b);
      for (var i = 0; i <= maxIndex; i++) {
        _subrs.add(subrs[i] ?? Uint8List(0));
      }
    }
    // .notdef first so that glyph 0 is the missing glyph.
    if (order.remove('.notdef')) order.insert(0, '.notdef');
    for (final name in order) {
      _byName[name] = _names.length;
      _names.add(name);
      _glyphs.add(glyphs[name]!);
    }
  }

  @override
  Affine get fontMatrix => _fontMatrix;

  @override
  int get glyphCount => _glyphs.length;

  @override
  List<String?>? get builtinEncoding => _encoding;

  @override
  int? glyphForName(String name) => _byName[name];

  @override
  int? glyphForCharCode(int code) {
    final encoding = _encoding;
    if (encoding == null || code < 0 || code > 255) return null;
    final name = encoding[code];
    return name == null ? null : _byName[name];
  }

  @override
  int? glyphForUnicode(int codePoint) => null;

  @override
  double advanceWidth(int gid) {
    final cached = _widths[gid];
    if (cached != null) return cached;
    glyphPath(gid);
    return _widths[gid] ?? 0;
  }

  @override
  VectorPath glyphPath(int gid) {
    final path = VectorPath();
    if (gid < 0 || gid >= _glyphs.length) return path;
    final run = Type1CharStringRunner(this, path);
    try {
      run.execute(_glyphs[gid], 0);
    } on Type1EndChar {
      // endchar.
      // ignore: avoid_catching_errors, malformed data surfaces as RangeError.
    } on RangeError {
      // Malformed charstring: keep what was drawn.
    }
    _widths[gid] = run.width;
    return path;
  }
}

@internal
final class Type1EndChar implements Exception {}

@internal
final class Type1CharStringRunner {
  Type1CharStringRunner(this.font, this.path);

  final Type1Font font;
  final VectorPath path;
  final List<double> stack = [];
  final List<double> ps = [];
  double x = 0;
  double y = 0;
  double sbx = 0;
  double width = 0;
  bool flexing = false;
  final List<double> flex = [];

  void execute(Uint8List b, int level) {
    if (level > 10) return;
    var i = 0;
    while (i < b.length) {
      final v = b[i];
      if (v >= 32) {
        if (v <= 246) {
          stack.add(v - 139.0);
          i++;
        } else if (v <= 250) {
          stack.add((v - 247) * 256.0 + b[i + 1] + 108);
          i += 2;
        } else if (v <= 254) {
          stack.add(-(v - 251) * 256.0 - b[i + 1] - 108);
          i += 2;
        } else {
          stack.add(
            ((b[i + 1] << 24) | (b[i + 2] << 16) | (b[i + 3] << 8) | b[i + 4])
                .toSigned(32)
                .toDouble(),
          );
          i += 5;
        }
        continue;
      }
      i++;
      final s = stack;
      double at(int k) => k < s.length ? s[k] : 0;
      switch (v) {
        case 13: // hsbw
          sbx = at(0);
          width = at(1);
          x = sbx;
          y = 0;
          s.clear();
        case 21: // rmoveto
          _move(x + at(0), y + at(1));
          s.clear();
        case 22: // hmoveto
          _move(x + at(0), y);
          s.clear();
        case 4: // vmoveto
          _move(x, y + at(0));
          s.clear();
        case 5: // rlineto
          _line(x + at(0), y + at(1));
          s.clear();
        case 6: // hlineto
          _line(x + at(0), y);
          s.clear();
        case 7: // vlineto
          _line(x, y + at(0));
          s.clear();
        case 8: // rrcurveto
          _curve(at(0), at(1), at(2), at(3), at(4), at(5));
          s.clear();
        case 30: // vhcurveto
          _curve(0, at(0), at(1), at(2), at(3), 0);
          s.clear();
        case 31: // hvcurveto
          _curve(at(0), 0, at(1), at(2), 0, at(3));
          s.clear();
        case 9: // closepath
          path.close();
          s.clear();
        case 10: // callsubr
          if (s.isEmpty) break;
          final n = s.removeLast().toInt();
          if (n >= 0 && n < font._subrs.length) {
            execute(font._subrs[n], level + 1);
          }
        case 11: // return
          return;
        case 14: // endchar
          path.close();
          throw Type1EndChar();
        case 1 || 3: // hstem vstem
          s.clear();
        case 12:
          _escape(b[i++], level);
        default:
          s.clear();
      }
    }
  }

  void _move(double nx, double ny) {
    x = nx;
    y = ny;
    if (!flexing) path.moveTo(x, y);
  }

  void _line(double nx, double ny) {
    x = nx;
    y = ny;
    path.lineTo(x, y);
  }

  void _curve(
    double dx1,
    double dy1,
    double dx2,
    double dy2,
    double dx3,
    double dy3,
  ) {
    final x1 = x + dx1;
    final y1 = y + dy1;
    final x2 = x1 + dx2;
    final y2 = y1 + dy2;
    x = x2 + dx3;
    y = y2 + dy3;
    path.cubicTo(x1, y1, x2, y2, x, y);
  }

  void _escape(int op, int level) {
    final s = stack;
    switch (op) {
      case 7: // sbw
        if (s.length >= 4) {
          sbx = s[0];
          width = s[2];
          x = s[0];
          y = s[1];
        }
        s.clear();
      case 12: // div
        if (s.length >= 2) {
          final b = s.removeLast();
          final a = s.removeLast();
          s.add(b == 0 ? 0 : a / b);
        }
      case 16: // callothersubr
        if (s.length < 2) {
          s.clear();
          return;
        }
        final other = s.removeLast().toInt();
        final n = s.removeLast().toInt().clamp(0, s.length);
        final args = s.sublist(s.length - n);
        s.length -= n;
        switch (other) {
          case 1:
            flexing = true;
            flex.clear();
          case 2:
            flex
              ..add(x)
              ..add(y);
          case 0:
            flexing = false;
            if (flex.length >= 14) {
              path
                ..cubicTo(flex[2], flex[3], flex[4], flex[5], flex[6], flex[7])
                ..cubicTo(
                  flex[8],
                  flex[9],
                  flex[10],
                  flex[11],
                  flex[12],
                  flex[13],
                );
              x = flex[12];
              y = flex[13];
            }
            ps
              ..add(y)
              ..add(x);
          case 3:
            ps.add(3);
          default:
            ps.addAll(args.reversed);
        }
      case 17: // pop
        s.add(ps.isEmpty ? 0 : ps.removeLast());
      case 33: // setcurrentpoint
        if (s.length >= 2) {
          x = s[0];
          y = s[1];
        }
        s.clear();
      case 6: // seac
        if (s.length >= 5) {
          final asb = s[0];
          final adx = s[1];
          final ady = s[2];
          final base = _std(s[3].toInt());
          final accent = _std(s[4].toInt());
          if (base != null) path.addPath(font.glyphPath(base));
          if (accent != null) {
            path.addPath(
              font.glyphPath(accent),
              Affine.translation(adx - asb, ady),
            );
          }
        }
        s.clear();
        throw Type1EndChar();
      default:
        s.clear();
    }
  }

  int? _std(int code) {
    if (code < 0 || code > 255) return null;
    final sid = standardEncodingSids[code];
    return sid == 0 ? null : font.glyphForName(cffStandardStrings[sid]);
  }
}
