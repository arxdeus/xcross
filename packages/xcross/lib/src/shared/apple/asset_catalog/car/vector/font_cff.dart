// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/font_glyph_font.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';

/// A CFF font program (Type 2 charstrings), name-keyed or CID-keyed.
@internal
final class CffFont extends GlyphFont {
  CffFont._(this._bytes);

  static CffFont parse(Uint8List bytes) {
    try {
      return CffFont._(bytes).._init();
      // ignore: avoid_catching_errors, malformed data surfaces as RangeError.
    } on RangeError {
      throw const FormatException('truncated CFF font');
    }
  }

  final Uint8List _bytes;
  late List<(int, int)> _charStrings;
  late List<(int, int)> _globalSubrs;
  final List<String> _strings = [];
  Affine _fontMatrix = const Affine(0.001, 0, 0, 0.001, 0, 0);

  /// gid -> SID (name-keyed) or CID.
  late List<int> _charset;
  bool _cid = false;
  final List<CffPrivate> _privates = [];

  /// gid -> index into [_privates].
  Uint8List? _fdSelect;
  List<String?>? _encoding;
  Map<String, int>? _byName;
  Map<int, int>? _byCid;
  final Map<int, double> _widths = {};

  List<(int, int)> _index(FontReader r) {
    final count = r.u16();
    if (count == 0) return const [];
    final size = r.u8();
    final offsets = [for (var i = 0; i <= count; i++) r.offset(size)];
    final base = r.pos - 1;
    r.pos = base + offsets.last;
    return [
      for (var i = 0; i < count; i++)
        (base + offsets[i], base + offsets[i + 1]),
    ];
  }

  Map<int, List<double>> _dict(int start, int end) {
    final out = <int, List<double>>{};
    var operands = <double>[];
    var i = start;
    while (i < end) {
      final b0 = _bytes[i];
      if (b0 <= 21) {
        var op = b0;
        i++;
        if (b0 == 12) op = 1200 + _bytes[i++];
        out[op] = operands;
        operands = [];
      } else if (b0 == 28) {
        operands.add(
          ((_bytes[i + 1] << 8) | _bytes[i + 2]).toSigned(16).toDouble(),
        );
        i += 3;
      } else if (b0 == 29) {
        operands.add(
          ((_bytes[i + 1] << 24) |
                  (_bytes[i + 2] << 16) |
                  (_bytes[i + 3] << 8) |
                  _bytes[i + 4])
              .toSigned(32)
              .toDouble(),
        );
        i += 5;
      } else if (b0 == 30) {
        final sb = StringBuffer();
        i++;
        var done = false;
        while (!done && i < end) {
          final b = _bytes[i++];
          for (final nib in [b >> 4, b & 15]) {
            if (nib <= 9) {
              sb.write(nib);
            } else if (nib == 10) {
              sb.write('.');
            } else if (nib == 11) {
              sb.write('E');
            } else if (nib == 12) {
              sb.write('E-');
            } else if (nib == 14) {
              sb.write('-');
            } else if (nib == 15) {
              done = true;
              break;
            }
          }
        }
        operands.add(double.tryParse(sb.toString()) ?? 0);
      } else if (b0 >= 32 && b0 <= 246) {
        operands.add(b0 - 139.0);
        i++;
      } else if (b0 >= 247 && b0 <= 250) {
        operands.add((b0 - 247) * 256.0 + _bytes[i + 1] + 108);
        i += 2;
      } else if (b0 >= 251 && b0 <= 254) {
        operands.add(-(b0 - 251) * 256.0 - _bytes[i + 1] - 108);
        i += 2;
      } else {
        i++;
      }
    }
    return out;
  }

  String _sid(int sid) {
    if (sid < cffStandardStrings.length) return cffStandardStrings[sid];
    final i = sid - cffStandardStrings.length;
    return i < _strings.length ? _strings[i] : '';
  }

  CffPrivate _private(Map<int, List<double>> dict) {
    final p = dict[18];
    if (p == null || p.length < 2) return CffPrivate(const [], 0, 0);
    final size = p[0].toInt();
    final offset = p[1].toInt();
    final priv = _dict(offset, offset + size);
    var subrs = const <(int, int)>[];
    final s = priv[19];
    if (s != null && s.isNotEmpty) {
      subrs = _index(FontReader(_bytes, offset + s[0].toInt()));
    }
    double first(int op) {
      final v = priv[op];
      return v == null || v.isEmpty ? 0 : v[0];
    }

    return CffPrivate(subrs, first(20), first(21));
  }

  void _init() {
    final r = FontReader(_bytes, _bytes[2]);
    _index(r); // Name INDEX.
    final topDicts = _index(r);
    final strings = _index(r);
    for (final (s, e) in strings) {
      _strings.add(String.fromCharCodes(_bytes, s, e));
    }
    _globalSubrs = _index(r);
    if (topDicts.isEmpty) throw const FormatException('CFF without fonts');
    final top = _dict(topDicts[0].$1, topDicts[0].$2);
    final cs = top[17];
    if (cs == null || cs.isEmpty) {
      throw const FormatException('CFF without CharStrings');
    }
    _charStrings = _index(FontReader(_bytes, cs[0].toInt()));
    final fm = top[1207];
    if (fm != null && fm.length == 6) {
      _fontMatrix = Affine(fm[0], fm[1], fm[2], fm[3], fm[4], fm[5]);
    }
    _cid = top.containsKey(1230);
    final n = _charStrings.length;
    _readCharset(top[15]?.firstOrNull?.toInt() ?? 0, n);
    if (_cid) {
      final fdArray = top[1236];
      if (fdArray != null && fdArray.isNotEmpty) {
        for (final (s, e) in _index(FontReader(_bytes, fdArray[0].toInt()))) {
          _privates.add(_private(_dict(s, e)));
        }
      }
      final fdSelect = top[1237];
      if (fdSelect != null && fdSelect.isNotEmpty) {
        _fdSelect = _readFdSelect(fdSelect[0].toInt(), n);
      }
    }
    if (_privates.isEmpty) _privates.add(_private(top));
    if (!_cid) _readEncoding(top[16]?.firstOrNull?.toInt() ?? 0);
  }

  void _readCharset(int offset, int n) {
    final charset = List<int>.filled(n, 0);
    if (offset <= 2) {
      // Predefined ISOAdobe (and Expert sets, approximated by identity).
      for (var g = 0; g < n; g++) {
        charset[g] = g;
      }
    } else {
      final r = FontReader(_bytes, offset);
      final format = r.u8();
      var g = 1;
      if (format == 0) {
        while (g < n) {
          charset[g++] = r.u16();
        }
      } else {
        while (g < n) {
          final first = r.u16();
          final left = format == 1 ? r.u8() : r.u16();
          for (var k = 0; k <= left && g < n; k++) {
            charset[g++] = first + k;
          }
        }
      }
    }
    _charset = charset;
  }

  Uint8List _readFdSelect(int offset, int n) {
    final out = Uint8List(n);
    final r = FontReader(_bytes, offset);
    final format = r.u8();
    if (format == 0) {
      for (var g = 0; g < n; g++) {
        out[g] = r.u8();
      }
    } else if (format == 3) {
      final ranges = r.u16();
      var first = r.u16();
      for (var i = 0; i < ranges; i++) {
        final fd = r.u8();
        final next = r.u16();
        for (var g = first; g < next && g < n; g++) {
          out[g] = fd;
        }
        first = next;
      }
    }
    return out;
  }

  void _readEncoding(int offset) {
    final enc = List<String?>.filled(256, null);
    if (offset == 0) {
      for (var c = 0; c < 256; c++) {
        final sid = standardEncodingSids[c];
        if (sid != 0) enc[c] = cffStandardStrings[sid];
      }
    } else if (offset == 1) {
      _encoding = null;
      return;
    } else {
      final r = FontReader(_bytes, offset);
      final format = r.u8();
      var g = 1;
      if (format & 0x7f == 0) {
        final count = r.u8();
        for (var i = 0; i < count; i++) {
          final code = r.u8();
          if (g < _charset.length) enc[code] = _sid(_charset[g]);
          g++;
        }
      } else {
        final ranges = r.u8();
        for (var i = 0; i < ranges; i++) {
          final first = r.u8();
          final left = r.u8();
          for (var k = 0; k <= left; k++) {
            if (g < _charset.length && first + k < 256) {
              enc[first + k] = _sid(_charset[g]);
            }
            g++;
          }
        }
      }
      if (format & 0x80 != 0) {
        final sups = r.u8();
        for (var i = 0; i < sups; i++) {
          final code = r.u8();
          enc[code] = _sid(r.u16());
        }
      }
    }
    _encoding = enc;
  }

  @override
  Affine get fontMatrix => _fontMatrix;

  @override
  int get glyphCount => _charStrings.length;

  @override
  List<String?>? get builtinEncoding => _encoding;

  @override
  int? glyphForName(String name) {
    if (_cid) return null;
    final map = _byName ??= {
      for (var g = _charset.length - 1; g >= 0; g--) _sid(_charset[g]): g,
    };
    return map[name];
  }

  @override
  int? glyphForCid(int cid) {
    if (!_cid) return super.glyphForCid(cid);
    final map = _byCid ??= {
      for (var g = _charset.length - 1; g >= 0; g--) _charset[g]: g,
    };
    return map[cid];
  }

  @override
  int? glyphForCharCode(int code) {
    final encoding = _encoding;
    if (encoding == null || code < 0 || code > 255) return null;
    final name = encoding[code];
    return name == null ? null : glyphForName(name);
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
    if (gid < 0 || gid >= _charStrings.length) return path;
    final fd = _fdSelect;
    final pi = fd == null ? 0 : fd[gid];
    final priv = _privates[pi < _privates.length ? pi : 0];
    final run = CffCharStringRunner(this, priv, path);
    try {
      run.execute(_charStrings[gid], 0);
    } on CffEndChar {
      // Normal termination.
      // ignore: avoid_catching_errors, malformed data surfaces as RangeError.
    } on RangeError {
      // Malformed charstring: keep what was drawn.
    }
    _widths[gid] = run.width ?? priv.defaultWidth;
    return path;
  }

  /// seac accent composition (deprecated endchar form).
  void _seac(VectorPath path, double adx, double ady, int bchar, int achar) {
    int? byCode(int code) {
      if (code < 0 || code > 255) return null;
      final sid = standardEncodingSids[code];
      return sid == 0 ? null : glyphForName(cffStandardStrings[sid]);
    }

    final base = byCode(bchar);
    final accent = byCode(achar);
    if (base != null) path.addPath(glyphPath(base));
    if (accent != null) {
      path.addPath(glyphPath(accent), Affine.translation(adx, ady));
    }
  }
}

@internal
final class CffPrivate {
  CffPrivate(this.subrs, this.defaultWidth, this.nominalWidth);

  final List<(int, int)> subrs;
  final double defaultWidth;
  final double nominalWidth;
}

@internal
final class CffEndChar implements Exception {}

int _bias(int count) => count < 1240
    ? 107
    : count < 33900
    ? 1131
    : 32768;

/// Type 2 charstring interpreter.
@internal
final class CffCharStringRunner {
  CffCharStringRunner(this.font, this.priv, this.path);

  final CffFont font;
  final CffPrivate priv;
  final VectorPath path;
  final List<double> stack = [];
  final List<double> transient = List.filled(32, 0);
  double x = 0;
  double y = 0;
  int stems = 0;
  double? width;
  bool widthDone = false;
  bool open = false;
  int depth = 0;

  void _width(bool hasExtra) {
    if (widthDone) return;
    widthDone = true;
    if (hasExtra) width = priv.nominalWidth + stack.removeAt(0);
  }

  void _moveTo(double nx, double ny) {
    if (open) path.close();
    x = nx;
    y = ny;
    path.moveTo(x, y);
    open = true;
  }

  void _lineTo(double nx, double ny) {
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

  void execute((int, int) range, int level) {
    if (level > 10) return;
    final b = font._bytes;
    var i = range.$1;
    final end = range.$2;
    while (i < end) {
      final v = b[i];
      if (v >= 32 || v == 28) {
        if (v == 28) {
          stack.add(((b[i + 1] << 8) | b[i + 2]).toSigned(16).toDouble());
          i += 3;
        } else if (v <= 246) {
          stack.add(v - 139.0);
          i++;
        } else if (v <= 250) {
          stack.add((v - 247) * 256.0 + b[i + 1] + 108);
          i += 2;
        } else if (v <= 254) {
          stack.add(-(v - 251) * 256.0 - b[i + 1] - 108);
          i += 2;
        } else {
          final fixed =
              ((b[i + 1] << 24) | (b[i + 2] << 16) | (b[i + 3] << 8) | b[i + 4])
                  .toSigned(32);
          stack.add(fixed / 65536);
          i += 5;
        }
        continue;
      }
      i++;
      switch (v) {
        case 1 || 3 || 18 || 23: // hstem vstem hstemhm vstemhm
          _width(stack.length.isOdd);
          stems += stack.length ~/ 2;
          stack.clear();
        case 19 || 20: // hintmask cntrmask
          _width(stack.length.isOdd);
          stems += stack.length ~/ 2;
          stack.clear();
          i += (stems + 7) ~/ 8;
        case 21: // rmoveto
          _width(stack.length > 2);
          _moveTo(x + _at(0), y + _at(1));
          stack.clear();
        case 22: // hmoveto
          _width(stack.length > 1);
          _moveTo(x + _at(0), y);
          stack.clear();
        case 4: // vmoveto
          _width(stack.length > 1);
          _moveTo(x, y + _at(0));
          stack.clear();
        case 5: // rlineto
          for (var k = 0; k + 1 < stack.length; k += 2) {
            _lineTo(x + stack[k], y + stack[k + 1]);
          }
          stack.clear();
        case 6 || 7: // hlineto vlineto
          var horizontal = v == 6;
          for (final d in stack) {
            horizontal ? _lineTo(x + d, y) : _lineTo(x, y + d);
            horizontal = !horizontal;
          }
          stack.clear();
        case 8: // rrcurveto
          for (var k = 0; k + 5 < stack.length; k += 6) {
            _curve(
              stack[k],
              stack[k + 1],
              stack[k + 2],
              stack[k + 3],
              stack[k + 4],
              stack[k + 5],
            );
          }
          stack.clear();
        case 24: // rcurveline
          var k = 0;
          for (; k + 7 < stack.length; k += 6) {
            _curve(
              stack[k],
              stack[k + 1],
              stack[k + 2],
              stack[k + 3],
              stack[k + 4],
              stack[k + 5],
            );
          }
          if (k + 1 < stack.length) _lineTo(x + stack[k], y + stack[k + 1]);
          stack.clear();
        case 25: // rlinecurve
          var k = 0;
          for (; k + 7 < stack.length; k += 2) {
            _lineTo(x + stack[k], y + stack[k + 1]);
          }
          if (k + 5 < stack.length) {
            _curve(
              stack[k],
              stack[k + 1],
              stack[k + 2],
              stack[k + 3],
              stack[k + 4],
              stack[k + 5],
            );
          }
          stack.clear();
        case 26: // vvcurveto
          var k = 0;
          var dx1 = 0.0;
          if (stack.length.isOdd) dx1 = stack[k++];
          for (; k + 3 < stack.length; k += 4) {
            _curve(dx1, stack[k], stack[k + 1], stack[k + 2], 0, stack[k + 3]);
            dx1 = 0;
          }
          stack.clear();
        case 27: // hhcurveto
          var k = 0;
          var dy1 = 0.0;
          if (stack.length.isOdd) dy1 = stack[k++];
          for (; k + 3 < stack.length; k += 4) {
            _curve(stack[k], dy1, stack[k + 1], stack[k + 2], stack[k + 3], 0);
            dy1 = 0;
          }
          stack.clear();
        case 30 || 31: // vhcurveto hvcurveto
          var horizontal = v == 31;
          var k = 0;
          while (k + 3 < stack.length) {
            final last = stack.length - k == 5;
            final extra = last ? stack[k + 4] : 0.0;
            if (horizontal) {
              _curve(
                stack[k],
                0,
                stack[k + 1],
                stack[k + 2],
                extra,
                stack[k + 3],
              );
            } else {
              _curve(
                0,
                stack[k],
                stack[k + 1],
                stack[k + 2],
                stack[k + 3],
                extra,
              );
            }
            k += last ? 5 : 4;
            horizontal = !horizontal;
          }
          stack.clear();
        case 10 || 29: // callsubr callgsubr
          if (stack.isEmpty) return;
          final subrs = v == 10 ? priv.subrs : font._globalSubrs;
          final idx = stack.removeLast().toInt() + _bias(subrs.length);
          if (idx >= 0 && idx < subrs.length) execute(subrs[idx], level + 1);
        case 11: // return
          return;
        case 14: // endchar
          _width(stack.length == 1 || stack.length == 5);
          if (open) path.close();
          open = false;
          if (stack.length >= 4) {
            final n = stack.length;
            font._seac(
              path,
              stack[n - 4],
              stack[n - 3],
              stack[n - 2].toInt(),
              stack[n - 1].toInt(),
            );
          }
          throw CffEndChar();
        case 12:
          _escape(b[i++]);
        default:
          stack.clear();
      }
    }
  }

  double _at(int k) => k < stack.length ? stack[k] : 0;

  void _escape(int op) {
    final s = stack;
    switch (op) {
      case 35: // flex
        if (s.length >= 12) {
          _curve(s[0], s[1], s[2], s[3], s[4], s[5]);
          _curve(s[6], s[7], s[8], s[9], s[10], s[11]);
        }
        s.clear();
      case 34: // hflex
        if (s.length >= 7) {
          final y0 = y;
          _curve(s[0], 0, s[1], s[2], s[3], 0);
          _curve(s[4], 0, s[5], y0 - y, s[6], 0);
        }
        s.clear();
      case 36: // hflex1
        if (s.length >= 9) {
          final y0 = y;
          _curve(s[0], s[1], s[2], s[3], s[4], 0);
          // The last point returns to the starting y.
          _curve(s[5], 0, s[6], s[7], s[8], y0 - y - s[7]);
        }
        s.clear();
      case 37: // flex1
        if (s.length >= 11) {
          final x0 = x;
          final y0 = y;
          var dx = 0.0;
          var dy = 0.0;
          for (var k = 0; k < 10; k += 2) {
            dx += s[k];
            dy += s[k + 1];
          }
          _curve(s[0], s[1], s[2], s[3], s[4], s[5]);
          final x1 = x + s[6];
          final y1 = y + s[7];
          final x2 = x1 + s[8];
          final y2 = y1 + s[9];
          double ex;
          double ey;
          if (dx.abs() > dy.abs()) {
            ex = x2 + s[10];
            ey = y0;
          } else {
            ex = x0;
            ey = y2 + s[10];
          }
          path.cubicTo(x1, y1, x2, y2, ex, ey);
          x = ex;
          y = ey;
        }
        s.clear();
      case 3: // and
        _binary((a, b) => a != 0 && b != 0 ? 1 : 0);
      case 4: // or
        _binary((a, b) => a != 0 || b != 0 ? 1 : 0);
      case 5: // not
        if (s.isNotEmpty) s.add(s.removeLast() == 0 ? 1 : 0);
      case 9: // abs
        if (s.isNotEmpty) s.add(s.removeLast().abs());
      case 10:
        _binary((a, b) => a + b);
      case 11:
        _binary((a, b) => a - b);
      case 12:
        _binary((a, b) => b == 0 ? 0 : a / b);
      case 14:
        if (s.isNotEmpty) s.add(-s.removeLast());
      case 15:
        _binary((a, b) => a == b ? 1 : 0);
      case 18:
        if (s.isNotEmpty) s.removeLast();
      case 20: // put
        if (s.length >= 2) {
          final idx = s.removeLast().toInt();
          final val = s.removeLast();
          if (idx >= 0 && idx < transient.length) transient[idx] = val;
        }
      case 21: // get
        if (s.isNotEmpty) {
          final idx = s.removeLast().toInt();
          s.add(idx >= 0 && idx < transient.length ? transient[idx] : 0);
        }
      case 22: // ifelse
        if (s.length >= 4) {
          final v2 = s.removeLast();
          final v1 = s.removeLast();
          final s2 = s.removeLast();
          final s1 = s.removeLast();
          s.add(v1 <= v2 ? s1 : s2);
        }
      case 23:
        s.add(0.5);
      case 24:
        _binary((a, b) => a * b);
      case 26:
        if (s.isNotEmpty) s.add(math.sqrt(s.removeLast().abs()));
      case 27:
        if (s.isNotEmpty) s.add(s.last);
      case 28:
        if (s.length >= 2) {
          final b = s.removeLast();
          final a = s.removeLast();
          s
            ..add(b)
            ..add(a);
        }
      case 29: // index
        if (s.isNotEmpty) {
          var idx = s.removeLast().toInt();
          if (idx < 0) idx = 0;
          s.add(idx < s.length ? s[s.length - 1 - idx] : 0);
        }
      case 30: // roll
        if (s.length >= 2) {
          final j = s.removeLast().toInt();
          final n = s.removeLast().toInt();
          if (n > 0 && n <= s.length) {
            final part = s.sublist(s.length - n);
            final shift = ((j % n) + n) % n;
            for (var k = 0; k < n; k++) {
              s[s.length - n + (k + shift) % n] = part[k];
            }
          }
        }
      default:
        s.clear();
    }
  }

  void _binary(double Function(double, double) f) {
    if (stack.length < 2) return;
    final b = stack.removeLast();
    final a = stack.removeLast();
    stack.add(f(a, b));
  }
}

/// StandardEncoding as code -> CFF standard string id (0 = unencoded).
@internal
final List<int> standardEncodingSids = () {
  final t = List<int>.filled(256, 0);
  for (var c = 32; c <= 126; c++) {
    t[c] = c - 31;
  }
  const high = [
    161, 96, 162, 97, 163, 98, 164, 99, 165, 100, 166, 101, 167, 102, //
    168, 103, 169, 104, 170, 105, 171, 106, 172, 107, 173, 108, 174, 109,
    175, 110, 177, 111, 178, 112, 179, 113, 180, 114, 182, 115, 183, 116,
    184, 117, 185, 118, 186, 119, 187, 120, 188, 121, 189, 122, 191, 123,
    193, 124, 194, 125, 195, 126, 196, 127, 197, 128, 198, 129, 199, 130,
    200, 131, 202, 132, 203, 133, 205, 134, 206, 135, 207, 136, 208, 137,
    225, 138, 227, 139, 232, 140, 233, 141, 234, 142, 235, 143, 241, 144,
    245, 145, 248, 146, 249, 147, 250, 148, 251, 149,
  ];
  for (var i = 0; i < high.length; i += 2) {
    t[high[i]] = high[i + 1];
  }
  return t;
}();

/// The 391 CFF standard strings (CFF specification, Appendix A).
@internal
final List<String> cffStandardStrings = [
  '.notdef',
  'space',
  'exclam',
  'quotedbl',
  'numbersign',
  'dollar',
  'percent',
  'ampersand',
  'quoteright',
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
  for (var c = 0x41; c <= 0x5A; c++) String.fromCharCode(c),
  'bracketleft',
  'backslash',
  'bracketright',
  'asciicircum',
  'underscore',
  'quoteleft',
  for (var c = 0x61; c <= 0x7A; c++) String.fromCharCode(c),
  'braceleft',
  'bar',
  'braceright',
  'asciitilde',
  'exclamdown',
  'cent',
  'sterling',
  'fraction',
  'yen',
  'florin',
  'section',
  'currency',
  'quotesingle',
  'quotedblleft',
  'guillemotleft',
  'guilsinglleft',
  'guilsinglright',
  'fi',
  'fl',
  'endash',
  'dagger',
  'daggerdbl',
  'periodcentered',
  'paragraph',
  'bullet',
  'quotesinglbase',
  'quotedblbase',
  'quotedblright',
  'guillemotright',
  'ellipsis',
  'perthousand',
  'questiondown',
  'grave',
  'acute',
  'circumflex',
  'tilde',
  'macron',
  'breve',
  'dotaccent',
  'dieresis',
  'ring',
  'cedilla',
  'hungarumlaut',
  'ogonek',
  'caron',
  'emdash',
  'AE',
  'ordfeminine',
  'Lslash',
  'Oslash',
  'OE',
  'ordmasculine',
  'ae',
  'dotlessi',
  'lslash',
  'oslash',
  'oe',
  'germandbls',
  'onesuperior',
  'logicalnot',
  'mu',
  'trademark',
  'Eth',
  'onehalf',
  'plusminus',
  'Thorn',
  'onequarter',
  'divide',
  'brokenbar',
  'degree',
  'thorn',
  'threequarters',
  'twosuperior',
  'registered',
  'minus',
  'eth',
  'multiply',
  'threesuperior',
  'copyright',
  'Aacute',
  'Acircumflex',
  'Adieresis',
  'Agrave',
  'Aring',
  'Atilde',
  'Ccedilla',
  'Eacute',
  'Ecircumflex',
  'Edieresis',
  'Egrave',
  'Iacute',
  'Icircumflex',
  'Idieresis',
  'Igrave',
  'Ntilde',
  'Oacute',
  'Ocircumflex',
  'Odieresis',
  'Ograve',
  'Otilde',
  'Scaron',
  'Uacute',
  'Ucircumflex',
  'Udieresis',
  'Ugrave',
  'Yacute',
  'Ydieresis',
  'Zcaron',
  'aacute',
  'acircumflex',
  'adieresis',
  'agrave',
  'aring',
  'atilde',
  'ccedilla',
  'eacute',
  'ecircumflex',
  'edieresis',
  'egrave',
  'iacute',
  'icircumflex',
  'idieresis',
  'igrave',
  'ntilde',
  'oacute',
  'ocircumflex',
  'odieresis',
  'ograve',
  'otilde',
  'scaron',
  'uacute',
  'ucircumflex',
  'udieresis',
  'ugrave',
  'yacute',
  'ydieresis',
  'zcaron',
  'exclamsmall',
  'Hungarumlautsmall',
  'dollaroldstyle',
  'dollarsuperior',
  'ampersandsmall',
  'Acutesmall',
  'parenleftsuperior',
  'parenrightsuperior',
  'twodotenleader',
  'onedotenleader',
  'zerooldstyle',
  'oneoldstyle',
  'twooldstyle',
  'threeoldstyle',
  'fouroldstyle',
  'fiveoldstyle',
  'sixoldstyle',
  'sevenoldstyle',
  'eightoldstyle',
  'nineoldstyle',
  'commasuperior',
  'threequartersemdash',
  'periodsuperior',
  'questionsmall',
  'asuperior',
  'bsuperior',
  'centsuperior',
  'dsuperior',
  'esuperior',
  'isuperior',
  'lsuperior',
  'msuperior',
  'nsuperior',
  'osuperior',
  'rsuperior',
  'ssuperior',
  'tsuperior',
  'ff',
  'ffi',
  'ffl',
  'parenleftinferior',
  'parenrightinferior',
  'Circumflexsmall',
  'hyphensuperior',
  'Gravesmall',
  for (var c = 0x41; c <= 0x5A; c++) '${String.fromCharCode(c)}small',
  'colonmonetary',
  'onefitted',
  'rupiah',
  'Tildesmall',
  'exclamdownsmall',
  'centoldstyle',
  'Lslashsmall',
  'Scaronsmall',
  'Zcaronsmall',
  'Dieresissmall',
  'Brevesmall',
  'Caronsmall',
  'Dotaccentsmall',
  'Macronsmall',
  'figuredash',
  'hypheninferior',
  'Ogoneksmall',
  'Ringsmall',
  'Cedillasmall',
  'questiondownsmall',
  'oneeighth',
  'threeeighths',
  'fiveeighths',
  'seveneighths',
  'onethird',
  'twothirds',
  'zerosuperior',
  'foursuperior',
  'fivesuperior',
  'sixsuperior',
  'sevensuperior',
  'eightsuperior',
  'ninesuperior',
  'zeroinferior',
  'oneinferior',
  'twoinferior',
  'threeinferior',
  'fourinferior',
  'fiveinferior',
  'sixinferior',
  'seveninferior',
  'eightinferior',
  'nineinferior',
  'centinferior',
  'dollarinferior',
  'periodinferior',
  'commainferior',
  'Agravesmall',
  'Aacutesmall',
  'Acircumflexsmall',
  'Atildesmall',
  'Adieresissmall',
  'Aringsmall',
  'AEsmall',
  'Ccedillasmall',
  'Egravesmall',
  'Eacutesmall',
  'Ecircumflexsmall',
  'Edieresissmall',
  'Igravesmall',
  'Iacutesmall',
  'Icircumflexsmall',
  'Idieresissmall',
  'Ethsmall',
  'Ntildesmall',
  'Ogravesmall',
  'Oacutesmall',
  'Ocircumflexsmall',
  'Otildesmall',
  'Odieresissmall',
  'OEsmall',
  'Oslashsmall',
  'Ugravesmall',
  'Uacutesmall',
  'Ucircumflexsmall',
  'Udieresissmall',
  'Yacutesmall',
  'Thornsmall',
  'Ydieresissmall',
  '001.000',
  '001.001',
  '001.002',
  '001.003',
  'Black',
  'Bold',
  'Book',
  'Light',
  'Medium',
  'Regular',
  'Roman',
  'Semibold',
];
