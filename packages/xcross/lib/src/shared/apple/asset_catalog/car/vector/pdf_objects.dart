// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart' as archive;
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/pdf_ccitt.dart';

// PDF object model, lexer, document reader (xref tables, xref streams,
// object streams, fallback scan) and stream filters.
//
// Object representation: names are Dart [String]s, strings are [PdfString],
// numbers are [num], arrays [List], dictionaries `Map<String, Object?>`,
// plus [PdfRef], [PdfStream], [bool], null and [PdfOp] (content keywords).

@internal
@immutable
final class PdfString {
  const PdfString(this.bytes);

  final Uint8List bytes;

  @override
  String toString() => latin1.decode(bytes);
}

@internal
@immutable
final class PdfRef {
  const PdfRef(this.number, this.generation);

  final int number;
  final int generation;

  @override
  bool operator ==(Object other) =>
      other is PdfRef &&
      other.number == number &&
      other.generation == generation;

  @override
  int get hashCode => Object.hash(number, generation);
}

@internal
@immutable
final class PdfOp {
  const PdfOp(this.name);

  final String name;

  @override
  String toString() => name;
}

@internal
final class PdfStream {
  PdfStream(this.dict, this.raw);

  final Map<String, Object?> dict;
  final Uint8List raw;
}

/// Thrown by the lexer at end of input.
@internal
final class PdfEof implements Exception {
  const PdfEof();
}

bool _isWs(int c) =>
    c == 0x20 || c == 0x0a || c == 0x0d || c == 0x09 || c == 0x0c || c == 0;

bool _isDelim(int c) =>
    c == 0x28 || // (
    c == 0x29 ||
    c == 0x3c || // <
    c == 0x3e ||
    c == 0x5b || // [
    c == 0x5d ||
    c == 0x7b || // {
    c == 0x7d ||
    c == 0x2f || // /
    c == 0x25; // %

bool _isRegular(int c) => !_isWs(c) && !_isDelim(c);

int _hexValue(int c) {
  if (c >= 0x30 && c <= 0x39) return c - 0x30;
  if (c >= 0x61 && c <= 0x66) return c - 0x61 + 10;
  if (c >= 0x41 && c <= 0x46) return c - 0x41 + 10;
  return -1;
}

/// Upper bound for one decoded stream, against decompression bombs.
@internal
const pdfMaxStreamBytes = 128 << 20;

/// Nesting limit for arrays and dictionaries (stack overflow guard).
const _maxNesting = 256;

@internal
final class PdfLexer {
  PdfLexer(this.bytes, [this.pos = 0]);

  final Uint8List bytes;
  int pos;
  int _nesting = 0;

  bool get atEnd {
    skipWs();
    return pos >= bytes.length;
  }

  void skipWs() {
    final b = bytes;
    while (pos < b.length) {
      final c = b[pos];
      if (_isWs(c)) {
        pos++;
      } else if (c == 0x25) {
        while (pos < b.length && b[pos] != 0x0a && b[pos] != 0x0d) {
          pos++;
        }
      } else {
        break;
      }
    }
  }

  /// Parses the next object. With [refs], `N G R` becomes a [PdfRef].
  Object? parse({bool refs = true}) {
    if (_nesting > _maxNesting) {
      throw const FormatException('PDF objects nested too deeply');
    }
    _nesting++;
    try {
      return _parse(refs);
    } finally {
      _nesting--;
    }
  }

  Object? _parse(bool refs) {
    skipWs();
    final b = bytes;
    if (pos >= b.length) throw const PdfEof();
    final c = b[pos];
    switch (c) {
      case 0x2f:
        return _name();
      case 0x28:
        return _literal();
      case 0x3c:
        if (pos + 1 < b.length && b[pos + 1] == 0x3c) {
          pos += 2;
          return _dict(refs);
        }
        return _hex();
      case 0x5b:
        pos++;
        final list = <Object?>[];
        while (true) {
          skipWs();
          if (pos >= b.length) return list;
          if (b[pos] == 0x5d) {
            pos++;
            return list;
          }
          list.add(parse(refs: refs));
        }
      case 0x5d || 0x3e || 0x29 || 0x7b || 0x7d:
        pos++;
        return PdfOp(String.fromCharCode(c));
    }
    if ((c >= 0x30 && c <= 0x39) || c == 0x2b || c == 0x2d || c == 0x2e) {
      final n = _number();
      if (refs && n is int && n >= 0) {
        final save = pos;
        skipWs();
        final gen = _tryInt();
        if (gen != null) {
          skipWs();
          if (pos < b.length &&
              b[pos] == 0x52 &&
              (pos + 1 >= b.length || !_isRegular(b[pos + 1]))) {
            pos++;
            return PdfRef(n, gen);
          }
        }
        pos = save;
      }
      return n;
    }
    final start = pos;
    while (pos < b.length && _isRegular(b[pos])) {
      pos++;
    }
    final word = latin1.decode(Uint8List.sublistView(b, start, pos));
    switch (word) {
      case 'true':
        return true;
      case 'false':
        return false;
      case 'null':
        return null;
    }
    return PdfOp(word);
  }

  int? _tryInt() {
    final b = bytes;
    var p = pos;
    var v = 0;
    var digits = 0;
    while (p < b.length && b[p] >= 0x30 && b[p] <= 0x39) {
      v = v * 10 + b[p] - 0x30;
      p++;
      digits++;
    }
    if (digits == 0 || (p < b.length && _isRegular(b[p]))) return null;
    pos = p;
    return v;
  }

  num _number() {
    final b = bytes;
    var neg = false;
    while (pos < b.length && (b[pos] == 0x2b || b[pos] == 0x2d)) {
      if (b[pos] == 0x2d) neg = !neg;
      pos++;
    }
    var intPart = 0;
    var isReal = false;
    var frac = 0.0;
    var scale = 0.1;
    while (pos < b.length) {
      final d = b[pos];
      if (d >= 0x30 && d <= 0x39) {
        if (isReal) {
          frac += (d - 0x30) * scale;
          scale /= 10;
        } else {
          intPart = intPart * 10 + d - 0x30;
        }
      } else if (d == 0x2e && !isReal) {
        isReal = true;
      } else {
        break;
      }
      pos++;
    }
    // Skip junk like "1.2.3" or "4-5" that some producers emit.
    while (pos < b.length && _isRegular(b[pos])) {
      final d = b[pos];
      if (!(d >= 0x30 && d <= 0x39) && d != 0x2e && d != 0x2d) break;
      pos++;
    }
    if (isReal) {
      final v = intPart + frac;
      return neg ? -v : v;
    }
    return neg ? -intPart : intPart;
  }

  String _name() {
    pos++;
    final b = bytes;
    final out = <int>[];
    while (pos < b.length && _isRegular(b[pos])) {
      var c = b[pos++];
      if (c == 0x23 && pos + 1 < b.length) {
        final h = _hexValue(b[pos]);
        final l = _hexValue(b[pos + 1]);
        if (h >= 0 && l >= 0) {
          c = h * 16 + l;
          pos += 2;
        }
      }
      out.add(c);
    }
    return latin1.decode(out);
  }

  PdfString _literal() {
    pos++;
    final b = bytes;
    final out = BytesBuilder(copy: false);
    var depth = 1;
    while (pos < b.length) {
      final c = b[pos++];
      if (c == 0x28) {
        depth++;
        out.addByte(c);
      } else if (c == 0x29) {
        if (--depth == 0) break;
        out.addByte(c);
      } else if (c == 0x5c) {
        if (pos >= b.length) break;
        final e = b[pos++];
        switch (e) {
          case 0x6e:
            out.addByte(0x0a);
          case 0x72:
            out.addByte(0x0d);
          case 0x74:
            out.addByte(0x09);
          case 0x62:
            out.addByte(0x08);
          case 0x66:
            out.addByte(0x0c);
          case 0x0d:
            if (pos < b.length && b[pos] == 0x0a) pos++;
          case 0x0a:
            break;
          default:
            if (e >= 0x30 && e <= 0x37) {
              var v = e - 0x30;
              for (var i = 0; i < 2 && pos < b.length; i++) {
                final d = b[pos];
                if (d < 0x30 || d > 0x37) break;
                v = v * 8 + d - 0x30;
                pos++;
              }
              out.addByte(v & 0xff);
            } else {
              out.addByte(e);
            }
        }
      } else {
        out.addByte(c);
      }
    }
    return PdfString(out.takeBytes());
  }

  PdfString _hex() {
    pos++;
    final b = bytes;
    final out = BytesBuilder(copy: false);
    var hi = -1;
    while (pos < b.length) {
      final c = b[pos++];
      if (c == 0x3e) break;
      final v = _hexValue(c);
      if (v < 0) continue;
      if (hi < 0) {
        hi = v;
      } else {
        out.addByte(hi * 16 + v);
        hi = -1;
      }
    }
    if (hi >= 0) out.addByte(hi * 16);
    return PdfString(out.takeBytes());
  }

  Map<String, Object?> _dict(bool refs) {
    final b = bytes;
    final map = <String, Object?>{};
    while (true) {
      skipWs();
      if (pos >= b.length) return map;
      if (b[pos] == 0x3e) {
        pos++;
        if (pos < b.length && b[pos] == 0x3e) pos++;
        return map;
      }
      final key = parse(refs: refs);
      if (key is! String) continue;
      skipWs();
      if (pos < b.length && b[pos] == 0x3e) {
        map[key] = null;
        continue;
      }
      map[key] = parse(refs: refs);
    }
  }
}

@internal
final class PdfXrefEntry {
  PdfXrefEntry.offset(this.offset) : stream = -1, index = 0;
  PdfXrefEntry.compressed(this.stream, this.index) : offset = -1;

  final int offset;
  final int stream;
  final int index;
}

int _indexOf(Uint8List b, List<int> pat, int from, [int? end]) {
  final last = (end ?? b.length) - pat.length;
  outer:
  for (var i = from; i <= last; i++) {
    for (var j = 0; j < pat.length; j++) {
      if (b[i + j] != pat[j]) continue outer;
    }
    return i;
  }
  return -1;
}

int _lastIndexOf(Uint8List b, List<int> pat, int from) {
  for (var i = from - pat.length; i >= 0; i--) {
    var ok = true;
    for (var j = 0; j < pat.length; j++) {
      if (b[i + j] != pat[j]) {
        ok = false;
        break;
      }
    }
    if (ok) return i;
  }
  return -1;
}

final _endstream = latin1.encode('endstream');
final _startxref = latin1.encode('startxref');

/// A parsed PDF file with lazy object loading.
@internal
final class PdfDocument {
  PdfDocument._(this.bytes, this.path);

  /// Opens [bytes]; throws [FormatException] (prefixed with [path]) when the
  /// file is not a usable PDF.
  factory PdfDocument.open(Uint8List bytes, String path) {
    final header = _indexOf(
      bytes,
      latin1.encode('%PDF-'),
      0,
      bytes.length < 1024 ? bytes.length : 1024,
    );
    if (header < 0) {
      throw FormatException('$path: not a PDF file (no %PDF- header)');
    }
    final doc = PdfDocument._(bytes, path);
    var ok = false;
    try {
      ok = doc._readXrefChain() && doc.trailer['Root'] != null;
    } on Object {
      ok = false;
    }
    if (!ok) doc._reconstruct();
    if (doc.trailer['Encrypt'] != null) {
      throw FormatException('$path: encrypted PDF files are not supported');
    }
    return doc;
  }

  final Uint8List bytes;
  final String path;
  final _xref = <int, PdfXrefEntry>{};
  Map<String, Object?> trailer = {};
  final _cache = <int, Object?>{};
  final _loading = <int>{};
  final _objStmCache = <int, (Uint8List, List<int>, int)>{};

  bool _readXrefChain() {
    final sx = _lastIndexOf(bytes, _startxref, bytes.length);
    if (sx < 0) return false;
    final lx = PdfLexer(bytes, sx + _startxref.length);
    var offset = lx.parse(refs: false);
    final seen = <int>{};
    while (offset is int && offset >= 0 && offset < bytes.length) {
      if (!seen.add(offset)) break;
      final t = _readXrefAt(offset);
      if (t == null) return false;
      for (final e in t.entries) {
        trailer.putIfAbsent(e.key, () => e.value);
      }
      final stm = t['XRefStm'];
      if (stm is int && seen.add(stm)) _readXrefAt(stm);
      offset = t['Prev'];
    }
    return _xref.isNotEmpty;
  }

  Map<String, Object?>? _readXrefAt(int offset) {
    final lx = PdfLexer(bytes, offset)..skipWs();
    final first = lx.parse(refs: false);
    if (first is PdfOp && first.name == 'xref') {
      while (true) {
        final start = lx.parse(refs: false);
        if (start is PdfOp && start.name == 'trailer') {
          final t = lx.parse();
          return t is Map<String, Object?> ? t : null;
        }
        final count = lx.parse(refs: false);
        if (start is! int || count is! int) return null;
        for (var i = 0; i < count; i++) {
          final off = lx.parse(refs: false);
          lx.parse(refs: false);
          final kind = lx.parse(refs: false);
          if (off is! int || kind is! PdfOp) return null;
          final n = start + i;
          if (kind.name == 'n' && !_xref.containsKey(n) && off > 0) {
            _xref[n] = PdfXrefEntry.offset(off);
          } else if (kind.name == 'f') {
            _xref.putIfAbsent(n, () => PdfXrefEntry.offset(-1));
          }
        }
      }
    }
    if (first is! int) return null;
    lx
      ..parse(refs: false)
      ..parse(refs: false);
    final obj = _parseIndirectBody(lx);
    if (obj is! PdfStream) return null;
    final d = obj.dict;
    final w = (d['W'] as List?)?.cast<num>();
    if (w == null || w.length < 3) return null;
    final data = decodeStream(obj).$1;
    final size = (d['Size'] as num?)?.toInt() ?? 0;
    final index = (d['Index'] as List?)?.cast<num>() ?? [0, size];
    final w0 = w[0].toInt();
    final w1 = w[1].toInt();
    final w2 = w[2].toInt();
    var p = 0;
    int field(int width) {
      var v = 0;
      for (var i = 0; i < width && p < data.length; i++) {
        v = (v << 8) | data[p++];
      }
      return v;
    }

    for (var s = 0; s + 1 < index.length; s += 2) {
      final start = index[s].toInt();
      final count = index[s + 1].toInt();
      for (var i = 0; i < count; i++) {
        if (p >= data.length) break;
        final type = w0 == 0 ? 1 : field(w0);
        final f1 = field(w1);
        final f2 = field(w2);
        final n = start + i;
        if (_xref.containsKey(n)) continue;
        if (type == 1) {
          _xref[n] = PdfXrefEntry.offset(f1);
        } else if (type == 2) {
          _xref[n] = PdfXrefEntry.compressed(f1, f2);
        } else {
          _xref[n] = PdfXrefEntry.offset(-1);
        }
      }
    }
    return d;
  }

  void _reconstruct() {
    _xref.clear();
    _cache.clear();
    trailer = {};
    final text = latin1.decode(bytes);
    final objRe = RegExp(r'(\d+)\s+(\d+)\s+obj\b');
    for (final m in objRe.allMatches(text)) {
      // Must start a line-ish token: not preceded by a digit.
      if (m.start > 0 && _isRegular(bytes[m.start - 1])) continue;
      _xref[int.parse(m.group(1)!)] = PdfXrefEntry.offset(m.start);
    }
    // Objects inside object streams.
    for (final n in _xref.keys.toList()) {
      final o = getObject(n);
      if (o is PdfStream && o.dict['Type'] == 'ObjStm') {
        try {
          final (_, nums, _) = _objStm(n);
          for (var i = 0; i < nums.length; i++) {
            _xref.putIfAbsent(nums[i], () => PdfXrefEntry.compressed(n, i));
          }
        } on Object {
          // ignore broken object streams
        }
      }
    }
    for (final m in RegExp(r'trailer\s*<<').allMatches(text)) {
      try {
        final t = PdfLexer(bytes, m.end - 2).parse();
        if (t is Map<String, Object?>) trailer.addAll(t);
      } on Object {
        // ignore
      }
    }
    if (trailer['Root'] == null) {
      for (final n in _xref.keys) {
        final o = getObject(n);
        final d = o is PdfStream ? o.dict : o;
        if (d is Map && d['Type'] == 'XRef') {
          for (final e in d.entries) {
            trailer.putIfAbsent(e.key as String, () => e.value);
          }
        }
        if (d is Map && d['Type'] == 'Catalog' && trailer['Root'] == null) {
          trailer['Root'] = PdfRef(n, 0);
        }
      }
    }
    if (trailer['Root'] == null) {
      throw FormatException('$path: damaged PDF file, no document catalog');
    }
  }

  Object? _parseIndirectBody(PdfLexer lx) {
    lx.skipWs();
    final kw = lx.parse(refs: false);
    if (kw is! PdfOp || kw.name != 'obj') {
      throw FormatException('$path: broken object header');
    }
    final obj = lx.parse();
    if (obj is! Map<String, Object?>) return obj;
    lx.skipWs();
    final b = bytes;
    if (lx.pos + 6 > b.length ||
        latin1.decode(Uint8List.sublistView(b, lx.pos, lx.pos + 6)) !=
            'stream') {
      return obj;
    }
    var start = lx.pos + 6;
    if (start < b.length && b[start] == 0x0d) start++;
    if (start < b.length && b[start] == 0x0a) start++;
    final len = resolve(obj['Length']);
    if (len is int && len >= 0 && start + len <= b.length) {
      final after = PdfLexer(b, start + len)..skipWs();
      if (_indexOf(b, _endstream, after.pos, after.pos + 9) == after.pos) {
        return PdfStream(obj, Uint8List.sublistView(b, start, start + len));
      }
    }
    var end = _indexOf(b, _endstream, start);
    if (end < 0) end = b.length;
    var e = end;
    if (e > start && b[e - 1] == 0x0a) e--;
    if (e > start && b[e - 1] == 0x0d) e--;
    return PdfStream(obj, Uint8List.sublistView(b, start, e));
  }

  (Uint8List, List<int>, int) _objStm(int n) {
    final cached = _objStmCache[n];
    if (cached != null) return cached;
    final s = getObject(n);
    if (s is! PdfStream) throw FormatException('$path: bad object stream');
    final data = decodeStream(s).$1;
    final count = (resolve(s.dict['N']) as num?)?.toInt() ?? 0;
    final first = (resolve(s.dict['First']) as num?)?.toInt() ?? 0;
    final lx = PdfLexer(data);
    final nums = <int>[];
    final offs = <int>[];
    for (var i = 0; i < count; i++) {
      final a = lx.parse(refs: false);
      final o = lx.parse(refs: false);
      if (a is! int || o is! int) break;
      nums.add(a);
      offs.add(o);
    }
    final res = (data, nums, first);
    _objStmOffsets[n] = offs;
    _objStmCache[n] = res;
    return res;
  }

  final _objStmOffsets = <int, List<int>>{};

  /// Loads indirect object [n] (null if missing or broken).
  Object? getObject(int n) {
    if (_cache.containsKey(n)) return _cache[n];
    final e = _xref[n];
    if (e == null || !_loading.add(n)) return null;
    Object? result;
    try {
      if (e.stream >= 0) {
        final (data, _, first) = _objStm(e.stream);
        final offs = _objStmOffsets[e.stream]!;
        if (e.index < offs.length) {
          result = PdfLexer(data, first + offs[e.index]).parse();
        }
      } else if (e.offset >= 0 && e.offset < bytes.length) {
        final lx = PdfLexer(bytes, e.offset)
          ..parse(refs: false)
          ..parse(refs: false);
        result = _parseIndirectBody(lx);
      }
    } on Object {
      result = null;
    } finally {
      _loading.remove(n);
    }
    return _cache[n] = result;
  }

  Object? resolve(Object? obj) {
    var o = obj;
    var depth = 0;
    while (o is PdfRef && depth++ < 32) {
      o = getObject(o.number);
    }
    return o is PdfRef ? null : o;
  }

  Map<String, Object?>? dict(Object? o) {
    final r = resolve(o);
    if (r is Map<String, Object?>) return r;
    if (r is PdfStream) return r.dict;
    return null;
  }

  List<Object?>? array(Object? o) {
    final r = resolve(o);
    return r is List<Object?> ? r : null;
  }

  double? number(Object? o) {
    final r = resolve(o);
    return r is num ? r.toDouble() : null;
  }

  List<double>? numbers(Object? o) {
    final a = array(o);
    if (a == null) return null;
    final out = <double>[];
    for (final v in a) {
      final n = number(v);
      if (n == null) return null;
      out.add(n);
    }
    return out;
  }

  /// Decodes [s] through its filters. Stops before an image-only filter
  /// (DCT, JPX, CCITT, JBIG2) and returns its name as the second value.
  (Uint8List, String?) decodeStream(PdfStream s) {
    final filters = _asList(resolve(s.dict['Filter'] ?? s.dict['F']));
    final parms = _asList(resolve(s.dict['DecodeParms'] ?? s.dict['DP']));
    var data = s.raw;
    for (var i = 0; i < filters.length; i++) {
      final f = resolve(filters[i]);
      final p = i < parms.length ? dict(parms[i]) : null;
      switch (f) {
        case 'FlateDecode' || 'Fl':
          try {
            data = applyPredictor(inflate(data), p);
          } on FormatException catch (e) {
            throw FormatException('$path: ${e.message}');
          }
        case 'LZWDecode' || 'LZW':
          final early = (number(p?['EarlyChange']) ?? 1).toInt();
          data = applyPredictor(lzwDecode(data, early), p);
          _checkSize(data);
        case 'ASCIIHexDecode' || 'AHx':
          data = asciiHexDecode(data);
        case 'ASCII85Decode' || 'A85':
          data = ascii85Decode(data);
        case 'RunLengthDecode' || 'RL':
          data = runLengthDecode(data);
        case 'DCTDecode' || 'DCT':
          return (data, 'DCTDecode');
        case 'JPXDecode':
          return (data, 'JPXDecode');
        case 'CCITTFaxDecode' || 'CCF':
          final cols = (number(p?['Columns']) ?? 1728).toInt();
          if (cols < 1 || cols > 1 << 16) {
            throw FormatException('$path: CCITT image is $cols columns wide');
          }
          data = ccittDecode(
            data,
            k: (number(p?['K']) ?? 0).toInt(),
            columns: cols,
            rows: (number(p?['Rows']) ?? 0).toInt(),
            encodedByteAlign: resolve(p?['EncodedByteAlign']) == true,
            blackIs1: resolve(p?['BlackIs1']) == true,
            endOfBlock: resolve(p?['EndOfBlock']) != false,
          );
        case 'JBIG2Decode':
          return (data, 'JBIG2Decode');
        case 'Crypt':
          break;
        default:
          return (data, '$f');
      }
    }
    return (data, null);
  }

  void _checkSize(Uint8List data) {
    if (data.length >= pdfMaxStreamBytes) {
      throw FormatException(
        '$path: a stream decompresses to more than '
        '${pdfMaxStreamBytes >> 20} MiB',
      );
    }
  }

  static List<Object?> _asList(Object? o) =>
      o == null ? const [] : (o is List<Object?> ? o : [o]);
}

/// zlib inflate that tolerates a missing/garbled header and truncation.
@internal
Uint8List inflate(Uint8List data) {
  var start = 0;
  if (data.length >= 2 &&
      (data[0] & 0x0f) == 8 &&
      ((data[0] << 8) | data[1]) % 31 == 0) {
    start = 2;
  }
  final out = PdfCappedOutput();
  try {
    archive.Inflate(Uint8List.sublistView(data, start), output: out);
  } on PdfStreamTooLarge {
    throw const FormatException(
      'a stream decompresses to more than ${pdfMaxStreamBytes >> 20} MiB',
    );
  } on Object {
    // Truncated or corrupt: keep what was decoded.
  }
  return out.getBytes();
}

@internal
final class PdfStreamTooLarge implements Exception {
  const PdfStreamTooLarge();
}

/// Stops inflating (by throwing [PdfStreamTooLarge]) at [pdfMaxStreamBytes].
@internal
final class PdfCappedOutput extends archive.OutputMemoryStream {
  void _check(int more) {
    if (length + more > pdfMaxStreamBytes) throw const PdfStreamTooLarge();
  }

  @override
  void writeByte(int value) {
    _check(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _check(length ?? bytes.length);
    super.writeBytes(bytes, length: length);
  }

  @override
  void writeStream(archive.InputStream stream) {
    _check(stream.length);
    super.writeStream(stream);
  }

  @override
  void writeBackReference(int distance, int count) {
    _check(count);
    super.writeBackReference(distance, count);
  }
}

@internal
Uint8List applyPredictor(Uint8List data, Map<String, Object?>? p) {
  if (p == null) return data;
  final predictor = (p['Predictor'] as num?)?.toInt() ?? 1;
  if (predictor < 2) return data;
  final colors = (p['Colors'] as num?)?.toInt() ?? 1;
  final bpc = (p['BitsPerComponent'] as num?)?.toInt() ?? 8;
  final columns = (p['Columns'] as num?)?.toInt() ?? 1;
  final bpp = (colors * bpc + 7) ~/ 8;
  final rowLen = (colors * bpc * columns + 7) ~/ 8;
  if (predictor == 2) {
    final out = Uint8List.fromList(data);
    if (bpc == 8) {
      for (var r = 0; r + rowLen <= out.length; r += rowLen) {
        for (var i = bpp; i < rowLen; i++) {
          out[r + i] = (out[r + i] + out[r + i - bpp]) & 0xff;
        }
      }
    }
    return out;
  }
  final rows = data.length ~/ (rowLen + 1);
  final out = Uint8List(rows * rowLen);
  for (var r = 0; r < rows; r++) {
    final src = r * (rowLen + 1);
    final type = data[src];
    final dst = r * rowLen;
    for (var i = 0; i < rowLen; i++) {
      final x = data[src + 1 + i];
      final a = i >= bpp ? out[dst + i - bpp] : 0;
      final b = r > 0 ? out[dst - rowLen + i] : 0;
      final c = (r > 0 && i >= bpp) ? out[dst - rowLen + i - bpp] : 0;
      int v;
      switch (type) {
        case 1:
          v = x + a;
        case 2:
          v = x + b;
        case 3:
          v = x + ((a + b) >> 1);
        case 4:
          final pp = a + b - c;
          final pa = (pp - a).abs();
          final pb = (pp - b).abs();
          final pc = (pp - c).abs();
          v = x + (pa <= pb && pa <= pc ? a : (pb <= pc ? b : c));
        default:
          v = x;
      }
      out[dst + i] = v & 0xff;
    }
  }
  return out;
}

@internal
Uint8List lzwDecode(Uint8List data, int earlyChange) {
  final out = BytesBuilder(copy: false);
  final prefix = Int32List(4096);
  final suffix = Uint8List(4096);
  final lengths = Int32List(4096);
  for (var i = 0; i < 256; i++) {
    prefix[i] = -1;
    suffix[i] = i;
    lengths[i] = 1;
  }
  var next = 258;
  var codeLen = 9;
  var prev = -1;
  var bitBuf = 0;
  var bitCount = 0;
  var p = 0;
  final tmp = Uint8List(4096);
  int firstByte(int start) {
    var code = start;
    while (prefix[code] >= 0) {
      code = prefix[code];
    }
    return suffix[code];
  }

  void emit(int start) {
    var code = start;
    final len = lengths[code];
    for (var i = len - 1; i >= 0; i--) {
      tmp[i] = suffix[code];
      code = prefix[code];
    }
    out.add(Uint8List.fromList(Uint8List.sublistView(tmp, 0, len)));
  }

  while (true) {
    while (bitCount < codeLen && p < data.length) {
      bitBuf = ((bitBuf << 8) | data[p++]) & 0xffffff;
      bitCount += 8;
    }
    if (bitCount < codeLen) break;
    final code = (bitBuf >> (bitCount - codeLen)) & ((1 << codeLen) - 1);
    bitCount -= codeLen;
    if (code == 256) {
      next = 258;
      codeLen = 9;
      prev = -1;
      continue;
    }
    if (code == 257) break;
    if (prev < 0) {
      if (code > 255) break;
      emit(code);
      prev = code;
      continue;
    }
    if (code < next) {
      emit(code);
      if (next < 4096) {
        prefix[next] = prev;
        suffix[next] = firstByte(code);
        lengths[next] = lengths[prev] + 1;
        next++;
      }
    } else if (code == next && next < 4096) {
      prefix[next] = prev;
      suffix[next] = firstByte(prev);
      lengths[next] = lengths[prev] + 1;
      next++;
      emit(code);
    } else {
      break;
    }
    prev = code;
    // Stop at the cap; decodeStream then rejects the stream.
    if (out.length >= pdfMaxStreamBytes) break;
    if (next + earlyChange >= (1 << codeLen) && codeLen < 12) codeLen++;
  }
  return out.takeBytes();
}

@internal
Uint8List asciiHexDecode(Uint8List data) {
  final out = BytesBuilder(copy: false);
  var hi = -1;
  for (final c in data) {
    if (c == 0x3e) break;
    final v = _hexValue(c);
    if (v < 0) continue;
    if (hi < 0) {
      hi = v;
    } else {
      out.addByte(hi * 16 + v);
      hi = -1;
    }
  }
  if (hi >= 0) out.addByte(hi * 16);
  return out.takeBytes();
}

@internal
Uint8List ascii85Decode(Uint8List data) {
  final out = BytesBuilder(copy: false);
  var i = 0;
  if (data.length >= 2 && data[0] == 0x3c && data[1] == 0x7e) i = 2;
  final group = <int>[];
  for (; i < data.length; i++) {
    final c = data[i];
    if (c == 0x7e) break;
    if (_isWs(c)) continue;
    if (c == 0x7a && group.isEmpty) {
      out.add(const [0, 0, 0, 0]);
      continue;
    }
    if (c < 0x21 || c > 0x75) continue;
    group.add(c - 0x21);
    if (group.length == 5) {
      var v = 0;
      for (final g in group) {
        v = v * 85 + g;
      }
      out.add([(v >> 24) & 0xff, (v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff]);
      group.clear();
    }
  }
  if (group.length > 1) {
    final n = group.length - 1;
    while (group.length < 5) {
      group.add(84);
    }
    var v = 0;
    for (final g in group) {
      v = v * 85 + g;
    }
    final bytes = [
      (v >> 24) & 0xff,
      (v >> 16) & 0xff,
      (v >> 8) & 0xff,
      v & 0xff,
    ];
    out.add(bytes.sublist(0, n));
  }
  return out.takeBytes();
}

@internal
Uint8List runLengthDecode(Uint8List data) {
  final out = BytesBuilder(copy: false);
  var i = 0;
  while (i < data.length) {
    final n = data[i++];
    if (n == 128) break;
    if (n < 128) {
      final end = i + n + 1 > data.length ? data.length : i + n + 1;
      out.add(Uint8List.sublistView(data, i, end));
      i = end;
    } else if (i < data.length) {
      out.add(Uint8List(257 - n)..fillRange(0, 257 - n, data[i]));
      i++;
    }
  }
  return out.takeBytes();
}
