// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';

/// An ICC matrix/TRC (RGB) or gray TRC profile, converting colors to sRGB.
///
/// `actool` color-matches every bitmap to sRGB for its 8-bit rendition
/// (wide-gamut sources additionally get a 16-bit extended-sRGB rendition
/// for P3 displays, which this compiler does not write), so a Display P3,
/// Adobe RGB or BT.2020 image must be converted, not just copied.
@internal
final class ColorProfile {
  ColorProfile._(this._lut, this._matrix, {required this.gray});

  /// Whether this is a single-channel (gray) profile.
  final bool gray;

  /// Per-channel linearization tables, [_lutSize] entries each (one table
  /// for gray profiles).
  final List<Float64List> _lut;

  /// Profile linear RGB to linear sRGB (row-major 3x3), null for gray.
  final Float64List? _matrix;

  static const _lutSize = 4096;

  /// sRGB colorants adapted to D50, as ICC profiles store them.
  static const _srgbD50 = [
    0.436065674, 0.385147095, 0.143066406, //
    0.222488403, 0.716873169, 0.060607910,
    0.013916016, 0.097076416, 0.714096069,
  ];

  /// Parses [icc]. Returns null when it is sRGB already (nothing to do),
  /// or when it can't be used: then [onWarning] (if any) is told why and
  /// the pixels are taken as sRGB, like an untagged image.
  static ColorProfile? parse(
    Uint8List icc,
    String path, {
    void Function(String warning)? onWarning,
  }) {
    try {
      return _parse(icc, path, onWarning);
    } on Object catch (error) {
      onWarning?.call(
        '$path: unreadable ICC color profile ($error), colors are taken as '
        'sRGB',
      );
      return null;
    }
  }

  static ColorProfile? _parse(
    Uint8List icc,
    String path,
    void Function(String warning)? onWarning,
  ) {
    final data = ByteData.sublistView(icc);
    String sig(int o) => String.fromCharCodes(icc, o, o + 4);
    final space = sig(16);
    final tags = <String, (int, int)>{};
    final count = data.getUint32(128);
    for (var i = 0; i < count; i++) {
      final o = 132 + i * 12;
      tags[sig(o)] = (data.getUint32(o + 4), data.getUint32(o + 8));
    }
    if (space == 'GRAY') {
      final k = tags['kTRC'];
      if (k == null) throw const FormatException('no kTRC');
      final lut = _curve(icc, k.$1);
      if (_isSrgbCurve(lut)) return null;
      return ColorProfile._([lut], null, gray: true);
    }
    if (space != 'RGB ') {
      onWarning?.call(
        '$path: ${space.trim()} color profiles are not supported, colors '
        'are taken as sRGB',
      );
      return null;
    }
    final names = ['rXYZ', 'gXYZ', 'bXYZ', 'rTRC', 'gTRC', 'bTRC'];
    if (!names.every(tags.containsKey)) {
      onWarning?.call(
        '$path: LUT-based ICC color profiles are not supported, colors are '
        'taken as sRGB',
      );
      return null;
    }
    double s15(int o) => data.getInt32(o) / 65536;
    // Columns: the XYZ of each colorant.
    final m = Float64List(9);
    for (var c = 0; c < 3; c++) {
      final o = tags[names[c]]!.$1;
      if (sig(o) != 'XYZ ') throw FormatException('bad ${names[c]}');
      for (var r = 0; r < 3; r++) {
        m[r * 3 + c] = s15(o + 8 + r * 4);
      }
    }
    final desc = tags['desc'];
    // ColorSync treats Apple's standard Rec.2020 display color space as
    // display-referred (BT.1886, gamma 2.4), not scene-referred (the
    // inverse camera OETF in its TRC). This matches CoreGraphics and
    // actool's 8-bit rendition of images tagged with that profile.
    final apple2020 =
        sig(80) == 'appl' &&
        desc != null &&
        _description(icc, desc.$1).startsWith('Rec. ITU-R BT.2020');
    final luts = apple2020
        ? List.filled(3, _powerCurve(2.4))
        : [for (var c = 3; c < 6; c++) _curve(icc, tags[names[c]]!.$1)];
    var srgb = luts.every(_isSrgbCurve);
    for (var i = 0; i < 9 && srgb; i++) {
      if ((m[i] - _srgbD50[i]).abs() > 0.003) srgb = false;
    }
    if (srgb) return null;
    return ColorProfile._(
      luts,
      _multiply(_invert(Float64List.fromList(_srgbD50)), m),
      gray: false,
    );
  }

  /// Converts [r], [g], [b] (`0..1`, not premultiplied) and returns 8-bit
  /// sRGB as `(r, g, b)`.
  (int, int, int) convert(double r, double g, double b) {
    double lin(Float64List lut, double v) {
      final x = v.clamp(0.0, 1.0) * (_lutSize - 1);
      final i = x.floor();
      if (i >= _lutSize - 1) return lut[_lutSize - 1];
      final f = x - i;
      return lut[i] + (lut[i + 1] - lut[i]) * f;
    }

    if (gray) {
      final v = _encode(lin(_lut[0], r));
      return (v, v, v);
    }
    final lr = lin(_lut[0], r);
    final lg = lin(_lut[1], g);
    final lb = lin(_lut[2], b);
    final m = _matrix!;
    return (
      _encode(m[0] * lr + m[1] * lg + m[2] * lb),
      _encode(m[3] * lr + m[4] * lg + m[5] * lb),
      _encode(m[6] * lr + m[7] * lg + m[8] * lb),
    );
  }

  /// Converts [r], [g], [b] (nominally `0..1`, but values decoded from
  /// YCbCr may lie outside: they are converted, not clipped, like
  /// ColorSync) and writes 8-bit sRGB to [out] at [o].
  void convertInto(double r, double g, double b, Uint8List out, int o) {
    double lin(Float64List lut, double v) {
      if (v < 0) return -lin(lut, -v);
      if (v > 1) {
        // Extend with the curve's slope at 1.
        final slope = (lut[_lutSize - 1] - lut[_lutSize - 2]) * (_lutSize - 1);
        return lut[_lutSize - 1] + (v - 1) * slope;
      }
      final x = v * (_lutSize - 1);
      final i = x.floor();
      if (i >= _lutSize - 1) return lut[_lutSize - 1];
      return lut[i] + (lut[i + 1] - lut[i]) * (x - i);
    }

    if (gray) {
      final v = _encode(lin(_lut[0], r));
      out[o] = v;
      out[o + 1] = v;
      out[o + 2] = v;
      return;
    }
    final lr = lin(_lut[0], r);
    final lg = lin(_lut[1], g);
    final lb = lin(_lut[2], b);
    final m = _matrix!;
    out[o] = _encode(m[0] * lr + m[1] * lg + m[2] * lb);
    out[o + 1] = _encode(m[3] * lr + m[4] * lg + m[5] * lb);
    out[o + 2] = _encode(m[6] * lr + m[7] * lg + m[8] * lb);
  }

  /// [source] converted to sRGB (premultiplied in, premultiplied out).
  BitmapSource convertBitmap(BitmapSource source) {
    final src = source.bgra;
    final out = Uint8List(src.length);
    for (var o = 0; o < src.length; o += 4) {
      final a = src[o + 3];
      if (a == 0) continue;
      final (r, g, b) = convert(src[o + 2] / a, src[o + 1] / a, src[o] / a);
      if (a == 255) {
        out[o] = b;
        out[o + 1] = g;
        out[o + 2] = r;
      } else {
        out[o] = (b * a + 127) ~/ 255;
        out[o + 1] = (g * a + 127) ~/ 255;
        out[o + 2] = (r * a + 127) ~/ 255;
      }
      out[o + 3] = a;
    }
    return BitmapSource(
      width: source.width,
      height: source.height,
      opaque: source.opaque,
      bgra: out,
    );
  }

  static final Uint8List _encodeLut = () {
    final t = Uint8List(_lutSize);
    for (var i = 0; i < _lutSize; i++) {
      final v = i / (_lutSize - 1);
      final e = v <= 0.0031308
          ? v * 12.92
          : 1.055 * math.pow(v, 1 / 2.4) - 0.055;
      t[i] = (e * 255).round().clamp(0, 255);
    }
    return t;
  }();

  static int _encode(double linear) {
    if (!(linear > 0)) return 0;
    if (linear >= 1) return 255;
    // The gamma curve is steep near 0: compute exactly there.
    if (linear < 0.02) {
      final e = linear <= 0.0031308
          ? linear * 12.92
          : 1.055 * math.pow(linear, 1 / 2.4) - 0.055;
      return (e * 255).round();
    }
    return _encodeLut[(linear * (_lutSize - 1)).round()];
  }

  static double _srgbDecode(double v) =>
      v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();

  static bool _isSrgbCurve(Float64List lut) {
    for (var i = 0; i < _lutSize; i += 64) {
      if ((lut[i] - _srgbDecode(i / (_lutSize - 1))).abs() > 0.002) {
        return false;
      }
    }
    return true;
  }

  static String _description(Uint8List icc, int o) {
    final data = ByteData.sublistView(icc);
    final sig = String.fromCharCodes(icc, o, o + 4);
    if (sig == 'desc') {
      final n = data.getUint32(o + 8);
      return n == 0 ? '' : String.fromCharCodes(icc, o + 12, o + 11 + n);
    }
    if (sig == 'mluc' && data.getUint32(o + 8) > 0) {
      final n = data.getUint32(o + 20);
      final start = o + data.getUint32(o + 24);
      return String.fromCharCodes([
        for (var i = 0; i + 1 < n; i += 2) data.getUint16(start + i),
      ]);
    }
    return '';
  }

  static Float64List _powerCurve(double gamma) => Float64List.fromList([
    for (var i = 0; i < _lutSize; i++)
      math.pow(i / (_lutSize - 1), gamma).toDouble(),
  ]);

  /// Samples the `curv` or `para` tag at [o] into a [_lutSize] table.
  static Float64List _curve(Uint8List icc, int o) {
    final data = ByteData.sublistView(icc);
    final type = String.fromCharCodes(icc, o, o + 4);
    final lut = Float64List(_lutSize);
    if (type == 'curv') {
      final n = data.getUint32(o + 8);
      if (n == 0) {
        for (var i = 0; i < _lutSize; i++) {
          lut[i] = i / (_lutSize - 1);
        }
      } else if (n == 1) {
        final gamma = data.getUint16(o + 12) / 256;
        for (var i = 0; i < _lutSize; i++) {
          lut[i] = math.pow(i / (_lutSize - 1), gamma).toDouble();
        }
      } else {
        for (var i = 0; i < _lutSize; i++) {
          final x = i / (_lutSize - 1) * (n - 1);
          final j = math.min(x.floor(), n - 2);
          final f = x - j;
          final a = data.getUint16(o + 12 + j * 2) / 65535;
          final b = data.getUint16(o + 14 + j * 2) / 65535;
          lut[i] = a + (b - a) * f;
        }
      }
      return lut;
    }
    if (type == 'para') {
      final fn = data.getUint16(o + 8);
      const counts = [1, 3, 4, 5, 7];
      if (fn >= counts.length) throw FormatException('para type $fn');
      final p = [
        for (var i = 0; i < counts[fn]; i++)
          data.getInt32(o + 12 + i * 4) / 65536,
      ];
      final g = p[0];
      for (var i = 0; i < _lutSize; i++) {
        final x = i / (_lutSize - 1);
        double pw(double v) => v <= 0 ? 0 : math.pow(v, g).toDouble();
        lut[i] = switch (fn) {
          0 => pw(x),
          1 => x >= -p[2] / p[1] ? pw(p[1] * x + p[2]) : 0,
          2 => x >= -p[2] / p[1] ? pw(p[1] * x + p[2]) + p[3] : p[3],
          3 => x >= p[4] ? pw(p[1] * x + p[2]) : p[3] * x,
          _ => x >= p[4] ? pw(p[1] * x + p[2]) + p[5] : p[3] * x + p[6],
        };
      }
      return lut;
    }
    throw FormatException('TRC type $type');
  }

  static Float64List _multiply(Float64List a, Float64List b) {
    final out = Float64List(9);
    for (var r = 0; r < 3; r++) {
      for (var c = 0; c < 3; c++) {
        var s = 0.0;
        for (var k = 0; k < 3; k++) {
          s += a[r * 3 + k] * b[k * 3 + c];
        }
        out[r * 3 + c] = s;
      }
    }
    return out;
  }

  static Float64List _invert(Float64List m) {
    final a = m[0];
    final b = m[1];
    final c = m[2];
    final d = m[3];
    final e = m[4];
    final f = m[5];
    final g = m[6];
    final h = m[7];
    final i = m[8];
    final det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g);
    return Float64List.fromList([
      (e * i - f * h) / det, (c * h - b * i) / det, (b * f - c * e) / det, //
      (f * g - d * i) / det, (a * i - c * g) / det, (c * d - a * f) / det,
      (d * h - e * g) / det, (b * g - a * h) / det, (a * e - b * d) / det,
    ]);
  }
}
