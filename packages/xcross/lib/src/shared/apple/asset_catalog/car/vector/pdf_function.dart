// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/pdf_objects.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';

// PDF functions (types 0, 2, 3, 4) and color spaces.

double _clamp(double v, double lo, double hi) =>
    v < lo ? lo : (v > hi ? hi : v);

@internal
abstract class PdfFunction {
  /// Builds a function from a dictionary, stream or array of 1-output
  /// functions. Returns null if unsupported or malformed.
  static PdfFunction? from(PdfDocument doc, Object? obj, [int depth = 0]) {
    if (depth > 8) return null;
    final o = doc.resolve(obj);
    if (o is List) {
      final parts = <PdfFunction>[];
      for (final f in o) {
        final p = from(doc, f, depth + 1);
        if (p == null) return null;
        parts.add(p);
      }
      return parts.isEmpty ? null : PdfArrayFunction(parts);
    }
    final d = doc.dict(o);
    if (d == null) return null;
    final domain = doc.numbers(d['Domain']) ?? const [0.0, 1.0];
    final range = doc.numbers(d['Range']);
    try {
      switch (doc.number(d['FunctionType'])?.toInt()) {
        case 0:
          if (o is! PdfStream) return null;
          return PdfSampledFunction.parse(doc, o, domain, range!);
        case 2:
          final c0 = doc.numbers(d['C0']) ?? const [0.0];
          final c1 = doc.numbers(d['C1']) ?? const [1.0];
          return PdfExponentialFunction(
            domain,
            range,
            c0,
            c1,
            doc.number(d['N']) ?? 1,
          );
        case 3:
          final fns = <PdfFunction>[];
          for (final f in doc.array(d['Functions']) ?? const <Object?>[]) {
            final p = from(doc, f, depth + 1);
            if (p == null) return null;
            fns.add(p);
          }
          if (fns.isEmpty) return null;
          return PdfStitchingFunction(
            domain,
            range,
            fns,
            doc.numbers(d['Bounds']) ?? const [],
            doc.numbers(d['Encode']) ??
                [
                  for (var i = 0; i < fns.length; i++) ...[0.0, 1.0],
                ],
          );
        case 4:
          if (o is! PdfStream) return null;
          final code = doc.decodeStream(o).$1;
          return PdfPostScriptFunction(
            domain,
            range!,
            PdfPostScriptFunction.compile(code),
          );
      }
    } on Object {
      return null;
    }
    return null;
  }

  List<double> call(List<double> input);

  /// True for an exponential function with N = 1 (linear in its input).
  bool get isLinear => false;
}

@internal
final class PdfArrayFunction extends PdfFunction {
  PdfArrayFunction(this.parts);

  final List<PdfFunction> parts;

  @override
  List<double> call(List<double> input) => [
    for (final p in parts) p(input).first,
  ];

  @override
  bool get isLinear => parts.every((p) => p.isLinear);
}

List<double> _clipRange(List<double> out, List<double>? range) {
  if (range == null) return out;
  for (var i = 0; i < out.length && 2 * i + 1 < range.length; i++) {
    out[i] = _clamp(out[i], range[2 * i], range[2 * i + 1]);
  }
  return out;
}

@internal
final class PdfExponentialFunction extends PdfFunction {
  PdfExponentialFunction(this.domain, this.range, this.c0, this.c1, this.n);

  final List<double> domain;
  final List<double>? range;
  final List<double> c0;
  final List<double> c1;
  final double n;

  @override
  bool get isLinear => n == 1;

  @override
  List<double> call(List<double> input) {
    final x = _clamp(input.isEmpty ? 0 : input[0], domain[0], domain[1]);
    final xn = n == 1 ? x : math.pow(x, n).toDouble();
    return _clipRange([
      for (var i = 0; i < c0.length; i++)
        c0[i] + xn * ((i < c1.length ? c1[i] : 1) - c0[i]),
    ], range);
  }
}

@internal
final class PdfStitchingFunction extends PdfFunction {
  PdfStitchingFunction(
    this.domain,
    this.range,
    this.fns,
    this.bounds,
    this.encode,
  );

  final List<double> domain;
  final List<double>? range;
  final List<PdfFunction> fns;
  final List<double> bounds;
  final List<double> encode;

  @override
  List<double> call(List<double> input) {
    final x = _clamp(input.isEmpty ? 0 : input[0], domain[0], domain[1]);
    var i = 0;
    while (i < bounds.length && x >= bounds[i]) {
      i++;
    }
    if (i >= fns.length) i = fns.length - 1;
    final lo = i == 0 ? domain[0] : bounds[i - 1];
    final hi = i < bounds.length ? bounds[i] : domain[1];
    final e0 = 2 * i < encode.length ? encode[2 * i] : 0.0;
    final e1 = 2 * i + 1 < encode.length ? encode[2 * i + 1] : 1.0;
    final t = hi == lo ? e0 : e0 + (x - lo) * (e1 - e0) / (hi - lo);
    return _clipRange(fns[i]([t]), range);
  }
}

@internal
final class PdfSampledFunction extends PdfFunction {
  PdfSampledFunction(
    this.domain,
    this.range,
    this.size,
    this.encode,
    this.decode,
    this.samples,
  );

  factory PdfSampledFunction.parse(
    PdfDocument doc,
    PdfStream s,
    List<double> domain,
    List<double> range,
  ) {
    final d = s.dict;
    final size = [for (final v in doc.numbers(d['Size'])!) v.toInt()];
    final bps = doc.number(d['BitsPerSample'])!.toInt();
    final m = size.length;
    final n = range.length ~/ 2;
    final encode =
        doc.numbers(d['Encode']) ??
        [
          for (final s in size) ...[0.0, (s - 1).toDouble()],
        ];
    final decode = doc.numbers(d['Decode']) ?? range;
    final data = doc.decodeStream(s).$1;
    var total = n;
    for (final s in size) {
      if (s < 1 || s > 1 << 16) {
        throw const FormatException('bad sampled function Size');
      }
      total *= s;
      if (total > 1 << 22) {
        throw const FormatException('sampled function too large');
      }
    }
    final samples = Float64List(total);
    final max = (math.pow(2, bps) - 1).toDouble();
    var bitPos = 0;
    for (var i = 0; i < total; i++) {
      var v = 0;
      for (var b = 0; b < bps; b++) {
        final byte = bitPos >> 3;
        final bit = byte < data.length
            ? (data[byte] >> (7 - (bitPos & 7))) & 1
            : 0;
        v = (v << 1) | bit;
        bitPos++;
      }
      samples[i] = v / max;
    }
    assert(m > 0, 'sampled function needs inputs');
    return PdfSampledFunction(domain, range, size, encode, decode, samples);
  }

  final List<double> domain;
  final List<double> range;
  final List<int> size;
  final List<double> encode;
  final List<double> decode;
  final Float64List samples;

  @override
  List<double> call(List<double> input) {
    final m = size.length;
    final n = range.length ~/ 2;
    final lo = List<int>.filled(m, 0);
    final frac = List<double>.filled(m, 0);
    for (var i = 0; i < m; i++) {
      final x = _clamp(
        i < input.length ? input[i] : 0,
        domain[2 * i],
        domain[2 * i + 1],
      );
      final dd = domain[2 * i + 1] - domain[2 * i];
      var e = dd == 0
          ? encode[2 * i]
          : encode[2 * i] +
                (x - domain[2 * i]) * (encode[2 * i + 1] - encode[2 * i]) / dd;
      e = _clamp(e, 0, (size[i] - 1).toDouble());
      lo[i] = e.floor().clamp(0, math.max(0, size[i] - 2));
      frac[i] = size[i] == 1 ? 0 : e - lo[i];
    }
    final out = List<double>.filled(n, 0);
    for (var corner = 0; corner < (1 << m); corner++) {
      var w = 1.0;
      var index = 0;
      var stride = 1;
      for (var i = 0; i < m; i++) {
        final up = (corner >> i) & 1;
        w *= up == 1 ? frac[i] : 1 - frac[i];
        final idx = math.min(lo[i] + up, size[i] - 1);
        index += idx * stride;
        stride *= size[i];
      }
      if (w == 0) continue;
      for (var j = 0; j < n; j++) {
        out[j] += w * samples[index * n + j];
      }
    }
    for (var j = 0; j < n; j++) {
      out[j] = decode[2 * j] + out[j] * (decode[2 * j + 1] - decode[2 * j]);
    }
    return _clipRange(out, range);
  }
}

/// PostScript calculator: the program compiles to a list of
/// numbers, operator names and nested lists for `{...} if/ifelse`.
@internal
final class PdfPostScriptFunction extends PdfFunction {
  PdfPostScriptFunction(this.domain, this.range, this.program);

  final List<double> domain;
  final List<double> range;
  final List<Object> program;

  static List<Object> compile(Uint8List code) {
    final lx = PdfLexer(code);
    List<Object> block() {
      final out = <Object>[];
      while (!lx.atEnd) {
        final t = lx.parse(refs: false);
        if (t is PdfOp) {
          if (t.name == '{') {
            out.add(block());
          } else if (t.name == '}') {
            return out;
          } else {
            out.add(t.name);
          }
        } else if (t is num) {
          out.add(t);
        } else if (t is bool) {
          out.add(t);
        }
      }
      return out;
    }

    lx.skipWs();
    final top = block();
    return top.length == 1 && top.first is List<Object>
        ? top.first as List<Object>
        : top;
  }

  @override
  List<double> call(List<double> input) {
    final st = <Object>[];
    for (var i = 0; i < domain.length ~/ 2; i++) {
      st.add(
        _clamp(
          i < input.length ? input[i] : 0,
          domain[2 * i],
          domain[2 * i + 1],
        ),
      );
    }
    _run(program, st, 0);
    final n = range.length ~/ 2;
    final out = List<double>.filled(n, 0);
    for (var i = n - 1; i >= 0; i--) {
      final v = st.isEmpty ? 0 : st.removeLast();
      out[i] = v is num ? v.toDouble() : (v == true ? 1 : 0);
    }
    return _clipRange(out, range);
  }

  static void _run(List<Object> prog, List<Object> st, int depth) {
    if (depth > 32) return;
    num pn() {
      final v = st.removeLast();
      return v is num ? v : 0;
    }

    Object pop() => st.removeLast();
    for (var i = 0; i < prog.length; i++) {
      final t = prog[i];
      if (t is num || t is bool) {
        st.add(t);
        continue;
      }
      if (t is List<Object>) {
        // Handled by the following if/ifelse.
        continue;
      }
      final op = t as String;
      switch (op) {
        case 'if':
          final body = prog[i - 1] as List<Object>;
          if (pop() == true) _run(body, st, depth + 1);
        case 'ifelse':
          final b2 = prog[i - 1] as List<Object>;
          final b1 = prog[i - 2] as List<Object>;
          _run(pop() == true ? b1 : b2, st, depth + 1);
        case 'abs':
          st.add(pn().abs());
        case 'add':
          final b = pn();
          st.add(pn() + b);
        case 'sub':
          final b = pn();
          st.add(pn() - b);
        case 'mul':
          final b = pn();
          st.add(pn() * b);
        case 'div':
          final b = pn();
          final a = pn();
          st.add(b == 0 ? 0.0 : a / b);
        case 'idiv':
          final b = pn().toInt();
          final a = pn().toInt();
          st.add(b == 0 ? 0 : a ~/ b);
        case 'mod':
          final b = pn().toInt();
          final a = pn().toInt();
          st.add(b == 0 ? 0 : a.remainder(b));
        case 'neg':
          st.add(-pn());
        case 'atan':
          final b = pn();
          final a = pn();
          var deg = math.atan2(a, b) * 180 / math.pi;
          if (deg < 0) deg += 360;
          st.add(deg);
        case 'ceiling':
          st.add(pn().ceilToDouble());
        case 'floor':
          st.add(pn().floorToDouble());
        case 'round':
          st.add((pn() + 0.5).floorToDouble());
        case 'truncate':
          st.add(pn().truncateToDouble());
        case 'cvi':
          st.add(pn().truncate());
        case 'cvr':
          st.add(pn().toDouble());
        case 'cos':
          st.add(math.cos(pn() * math.pi / 180));
        case 'sin':
          st.add(math.sin(pn() * math.pi / 180));
        case 'sqrt':
          st.add(math.sqrt(pn()));
        case 'exp':
          final e = pn();
          st.add(math.pow(pn(), e).toDouble());
        case 'ln':
          st.add(math.log(pn()));
        case 'log':
          st.add(math.log(pn()) / math.ln10);
        case 'eq':
          final b = pop();
          st.add(pop() == b);
        case 'ne':
          final b = pop();
          st.add(pop() != b);
        case 'gt':
          final b = pn();
          st.add(pn() > b);
        case 'ge':
          final b = pn();
          st.add(pn() >= b);
        case 'lt':
          final b = pn();
          st.add(pn() < b);
        case 'le':
          final b = pn();
          st.add(pn() <= b);
        case 'and' || 'or' || 'xor':
          final b = pop();
          final a = pop();
          if (a is bool && b is bool) {
            st.add(op == 'and' ? a && b : (op == 'or' ? a || b : a != b));
          } else {
            final x = (a as num).toInt();
            final y = (b as num).toInt();
            st.add(op == 'and' ? x & y : (op == 'or' ? x | y : x ^ y));
          }
        case 'not':
          final a = pop();
          st.add(a is bool ? !a : ~(a as num).toInt());
        case 'bitshift':
          final s = pn().toInt();
          final a = pn().toInt();
          st.add(s >= 0 ? a << s : a >> -s);
        case 'true':
          st.add(true);
        case 'false':
          st.add(false);
        case 'dup':
          st.add(st.last);
        case 'pop':
          pop();
        case 'exch':
          final b = pop();
          final a = pop();
          st
            ..add(b)
            ..add(a);
        case 'copy':
          final n = pn().toInt();
          st.addAll(st.sublist(st.length - n));
        case 'index':
          final n = pn().toInt();
          st.add(st[st.length - 1 - n]);
        case 'roll':
          final j = pn().toInt();
          final n = pn().toInt();
          if (n > 0) {
            final part = st.sublist(st.length - n);
            st.removeRange(st.length - n, st.length);
            final k = ((j % n) + n) % n;
            st
              ..addAll(part.sublist(n - k))
              ..addAll(part.sublist(0, n - k));
          }
      }
    }
  }
}

/// A PDF color space resolved to an sRGB converter.
@internal
abstract class PdfColorSpace {
  int get components;

  VectorColor toRgb(List<double> c);

  List<double> get initial => List<double>.filled(components, 0);

  /// Default image Decode array for [bpc] bits per component.
  List<double> defaultDecode(int bpc) => [
    for (var i = 0; i < components; i++) ...[0.0, 1.0],
  ];

  static final gray = PdfDeviceGray();
  static final rgb = PdfDeviceRgb();
  static final cmyk = PdfDeviceCmyk();

  /// Resolves [obj] (a name or array), looking names up in [resources]'
  /// /ColorSpace. Null if unsupported; [warn] receives a feature name.
  static PdfColorSpace? from(
    PdfDocument doc,
    Object? obj,
    Map<String, Object?>? resources,
    void Function(String feature) warn, [
    int depth = 0,
  ]) {
    if (depth > 8) return null;
    final o = doc.resolve(obj);
    if (o is String) {
      switch (o) {
        case 'DeviceGray' || 'G' || 'CalGray':
          return gray;
        case 'DeviceRGB' || 'RGB' || 'CalRGB':
          return rgb;
        case 'DeviceCMYK' || 'CMYK':
          return cmyk;
        case 'Pattern':
          return PdfPatternSpace(null);
      }
      final named = doc.dict(resources?['ColorSpace'])?[o];
      if (named != null) {
        return from(doc, named, null, warn, depth + 1);
      }
      warn('color space /$o');
      return null;
    }
    if (o is! List || o.isEmpty) return null;
    final kind = doc.resolve(o.first);
    switch (kind) {
      case 'CalGray' || 'DeviceGray' || 'G':
        return gray;
      case 'CalRGB' || 'DeviceRGB' || 'RGB':
        return rgb;
      case 'DeviceCMYK' || 'CMYK':
        return cmyk;
      case 'Lab':
        final d = o.length > 1 ? doc.dict(o[1]) : null;
        return PdfLabSpace(
          doc.numbers(d?['WhitePoint']) ?? const [0.9505, 1.0, 1.089],
          doc.numbers(d?['Range']) ?? const [-100.0, 100.0, -100.0, 100.0],
        );
      case 'ICCBased':
        final d = o.length > 1 ? doc.dict(o[1]) : null;
        final alt = d?['Alternate'];
        if (alt != null) {
          final cs = from(doc, alt, resources, warn, depth + 1);
          if (cs != null) return cs;
        }
        return switch (doc.number(d?['N'])?.toInt()) {
          1 => gray,
          4 => cmyk,
          _ => rgb,
        };
      case 'Indexed' || 'I':
        if (o.length < 4) return null;
        final base = from(doc, o[1], resources, warn, depth + 1);
        if (base == null) return null;
        final hival = doc.number(o[2])?.toInt() ?? 0;
        final lookupObj = doc.resolve(o[3]);
        final lookup = lookupObj is PdfString
            ? lookupObj.bytes
            : (lookupObj is PdfStream
                  ? doc.decodeStream(lookupObj).$1
                  : Uint8List(0));
        return PdfIndexedSpace(base, hival, lookup);
      case 'Separation' || 'DeviceN':
        final isSep = kind == 'Separation';
        if (o.length < 4) return null;
        final names = doc.resolve(o[1]);
        final n = isSep ? 1 : (names is List ? names.length : 1);
        final alt = from(doc, o[2], resources, warn, depth + 1);
        final fn = PdfFunction.from(doc, o[3]);
        if (alt == null || fn == null) {
          warn('$kind color space');
          return null;
        }
        return PdfTintedSpace(n, alt, fn);
      case 'Pattern':
        final under = o.length > 1
            ? from(doc, o[1], resources, warn, depth + 1)
            : null;
        return PdfPatternSpace(under);
    }
    warn('color space /$kind');
    return null;
  }
}

@internal
final class PdfDeviceGray extends PdfColorSpace {
  @override
  int get components => 1;

  @override
  VectorColor toRgb(List<double> c) {
    final v = _clamp(c.isEmpty ? 0 : c[0], 0, 1);
    return VectorColor(v, v, v);
  }
}

@internal
final class PdfDeviceRgb extends PdfColorSpace {
  @override
  int get components => 3;

  @override
  VectorColor toRgb(List<double> c) => c.length < 3
      ? VectorColor.black
      : VectorColor(_clamp(c[0], 0, 1), _clamp(c[1], 0, 1), _clamp(c[2], 0, 1));
}

@internal
final class PdfDeviceCmyk extends PdfColorSpace {
  @override
  int get components => 4;

  @override
  List<double> get initial => [0, 0, 0, 1];

  @override
  VectorColor toRgb(List<double> c) {
    if (c.length < 4) return VectorColor.black;
    final k = _clamp(c[3], 0, 1);
    return VectorColor(
      (1 - _clamp(c[0], 0, 1)) * (1 - k),
      (1 - _clamp(c[1], 0, 1)) * (1 - k),
      (1 - _clamp(c[2], 0, 1)) * (1 - k),
    );
  }
}

@internal
final class PdfLabSpace extends PdfColorSpace {
  PdfLabSpace(this.white, this.range);

  final List<double> white;
  final List<double> range;

  @override
  int get components => 3;

  @override
  List<double> get initial => [
    0,
    _clamp(0, range[0], range[1]),
    _clamp(0, range[2], range[3]),
  ];

  @override
  List<double> defaultDecode(int bpc) => [0, 100, ...range];

  @override
  VectorColor toRgb(List<double> c) {
    if (c.length < 3) return VectorColor.black;
    final l = c[0];
    final a = _clamp(c[1], range[0], range[1]);
    final b = _clamp(c[2], range[2], range[3]);
    double g(double x) => x >= 6 / 29 ? x * x * x : 108 / 841 * (x - 4 / 29);
    final m = (l + 16) / 116;
    final x = white[0] * g(m + a / 500);
    final y = white[1] * g(m);
    final z = white[2] * g(m - b / 200);
    // XYZ (D65-ish) to linear sRGB, then gamma.
    final r = 3.2406 * x - 1.5372 * y - 0.4986 * z;
    final gg = -0.9689 * x + 1.8758 * y + 0.0415 * z;
    final bl = 0.0557 * x - 0.2040 * y + 1.0570 * z;
    double gamma(double v) {
      final cv = _clamp(v, 0, 1);
      return cv <= 0.0031308
          ? 12.92 * cv
          : 1.055 * math.pow(cv, 1 / 2.4) - 0.055;
    }

    return VectorColor(gamma(r), gamma(gg), gamma(bl));
  }
}

@internal
final class PdfIndexedSpace extends PdfColorSpace {
  PdfIndexedSpace(this.base, this.hival, this.lookup);

  final PdfColorSpace base;
  final int hival;
  final Uint8List lookup;

  @override
  int get components => 1;

  @override
  List<double> defaultDecode(int bpc) => [0, (1 << bpc) - 1.0];

  @override
  VectorColor toRgb(List<double> c) {
    final i = (c.isEmpty ? 0 : c[0]).round().clamp(0, hival);
    final n = base.components;
    final comps = <double>[];
    final ranges = base.defaultDecode(8);
    for (var j = 0; j < n; j++) {
      final k = i * n + j;
      final v = k < lookup.length ? lookup[k] / 255 : 0.0;
      comps.add(ranges[2 * j] + v * (ranges[2 * j + 1] - ranges[2 * j]));
    }
    return base.toRgb(comps);
  }
}

@internal
final class PdfTintedSpace extends PdfColorSpace {
  PdfTintedSpace(this.components, this.alt, this.fn);

  @override
  final int components;
  final PdfColorSpace alt;
  final PdfFunction fn;
  final _cache = <int, VectorColor>{};

  @override
  List<double> get initial => List<double>.filled(components, 1);

  @override
  VectorColor toRgb(List<double> c) {
    if (components == 1) {
      final key = (_clamp(c.isEmpty ? 0 : c[0], 0, 1) * 4096).round();
      return _cache[key] ??= alt.toRgb(fn([key / 4096]));
    }
    return alt.toRgb(fn(c));
  }
}

/// The /Pattern color space; [under] is set for uncolored tiling patterns.
@internal
final class PdfPatternSpace extends PdfColorSpace {
  PdfPatternSpace(this.under);

  final PdfColorSpace? under;

  @override
  int get components => under?.components ?? 0;

  @override
  VectorColor toRgb(List<double> c) => under?.toRgb(c) ?? VectorColor.black;
}
