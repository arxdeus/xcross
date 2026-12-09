// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';

/// Converts non-linear RGB in another gamut and/or an HDR transfer (H.273
/// ColourPrimaries / TransferCharacteristics) to SDR sRGB. No ICC: SDR
/// transfers are treated as the sRGB curve, HDR (PQ, HLG) is tone mapped
/// with SDR reference white at 203 nits.
@internal
final class HeifColorTransform {
  HeifColorTransform._(this._matrix, this._transfer);

  /// A transform for the signalled code points, or null when the input is
  /// already (close enough to) sRGB.
  static HeifColorTransform? of(int? primaries, int? transfer) {
    final hdr = transfer == 16 || transfer == 18;
    final p = primaries ?? 1;
    final gamut = p != 1 && p != 2 && _primaries.containsKey(p);
    if (!hdr && !gamut) return null;
    final m = gamut ? _toBt709(_primaries[p]!) : null;
    return HeifColorTransform._(m, hdr ? transfer! : 13);
  }

  final Float64List? _matrix;
  final int _transfer;

  static const _lutSize = 4096;
  late final Float64List _linear = _buildLinear();
  static final Uint8List _encode = _buildEncode();

  Float64List _buildLinear() {
    final lut = Float64List(_lutSize);
    for (var i = 0; i < _lutSize; i++) {
      final e = i / (_lutSize - 1);
      lut[i] = switch (_transfer) {
        16 => _pqEotf(e) / 203,
        18 => _hlgInverseOetf(e),
        _ => _srgbEotf(e),
      };
    }
    return lut;
  }

  static Uint8List _buildEncode() {
    final lut = Uint8List(_lutSize);
    for (var i = 0; i < _lutSize; i++) {
      final l = i / (_lutSize - 1);
      final v = l <= 0.0031308
          ? 12.92 * l
          : 1.055 * math.pow(l, 1 / 2.4) - 0.055;
      lut[i] = (v * 255 + 0.5).clamp(0, 255).toInt();
    }
    return lut;
  }

  /// Transforms non-linear [r], [g], [b] in [0, 1] and writes 8-bit sRGB to
  /// [out] at [o].
  void apply(double r, double g, double b, Uint8List out, int o) {
    const n = _lutSize - 1;
    var lr = _linear[(r.clamp(0.0, 1.0) * n + 0.5).toInt()];
    var lg = _linear[(g.clamp(0.0, 1.0) * n + 0.5).toInt()];
    var lb = _linear[(b.clamp(0.0, 1.0) * n + 0.5).toInt()];
    if (_transfer == 18) {
      // HLG OOTF (system gamma 1.2 at 1000 nits), scene -> display.
      final ys = 0.2627 * lr + 0.6780 * lg + 0.0593 * lb;
      final k = ys > 0 ? 1000 / 203 * math.pow(ys, 0.2) : 0.0;
      lr *= k;
      lg *= k;
      lb *= k;
    }
    final m = _matrix;
    if (m != null) {
      final tr = m[0] * lr + m[1] * lg + m[2] * lb;
      final tg = m[3] * lr + m[4] * lg + m[5] * lb;
      final tb = m[6] * lr + m[7] * lg + m[8] * lb;
      lr = tr;
      lg = tg;
      lb = tb;
    }
    if (_transfer == 16 || _transfer == 18) {
      // Keep SDR range up to a knee, roll highlights off smoothly towards
      // 1.0 (exponential shoulder, slope 1 at the knee), on max channel.
      final mx = math.max(lr, math.max(lg, lb));
      const knee = 0.75;
      if (mx > knee) {
        final y = knee + (1 - knee) * (1 - math.exp(-(mx - knee) / (1 - knee)));
        final t = y / mx;
        lr *= t;
        lg *= t;
        lb *= t;
      }
    }
    out[o] = _encode[(lr.clamp(0.0, 1.0) * n + 0.5).toInt()];
    out[o + 1] = _encode[(lg.clamp(0.0, 1.0) * n + 0.5).toInt()];
    out[o + 2] = _encode[(lb.clamp(0.0, 1.0) * n + 0.5).toInt()];
  }

  static double _srgbEotf(double e) =>
      e <= 0.04045 ? e / 12.92 : math.pow((e + 0.055) / 1.055, 2.4).toDouble();

  /// SMPTE ST 2084 EOTF, in nits.
  static double _pqEotf(double e) {
    const m1 = 0.1593017578125;
    const m2 = 78.84375;
    const c1 = 0.8359375;
    const c2 = 18.8515625;
    const c3 = 18.6875;
    final p = math.pow(e, 1 / m2);
    final num = math.max(p - c1, 0);
    return 10000 * math.pow(num / (c2 - c3 * p), 1 / m1).toDouble();
  }

  /// ARIB STD-B67 inverse OETF, scene light in [0, 1].
  static double _hlgInverseOetf(double e) {
    const a = 0.17883277;
    const b = 0.28466892;
    const c = 0.55991073;
    return e <= 0.5 ? e * e / 3 : (math.exp((e - c) / a) + b) / 12;
  }

  /// xy chromaticities: R, G, B, white.
  static const _primaries = <int, List<double>>{
    1: [0.64, 0.33, 0.30, 0.60, 0.15, 0.06, 0.3127, 0.3290],
    4: [0.67, 0.33, 0.21, 0.71, 0.14, 0.08, 0.310, 0.316],
    5: [0.64, 0.33, 0.29, 0.60, 0.15, 0.06, 0.3127, 0.3290],
    6: [0.630, 0.340, 0.310, 0.595, 0.155, 0.070, 0.3127, 0.3290],
    7: [0.630, 0.340, 0.310, 0.595, 0.155, 0.070, 0.3127, 0.3290],
    9: [0.708, 0.292, 0.170, 0.797, 0.131, 0.046, 0.3127, 0.3290],
    11: [0.680, 0.320, 0.265, 0.690, 0.150, 0.060, 0.314, 0.351],
    12: [0.680, 0.320, 0.265, 0.690, 0.150, 0.060, 0.3127, 0.3290],
  };

  /// RGB(source) -> RGB(BT.709) in linear light (no chromatic adaptation;
  /// white points other than D65 map white to white).
  static Float64List _toBt709(List<double> src) {
    final a = _rgbToXyz(src);
    final b = _invert(_rgbToXyz(_primaries[1]!));
    return _mul(b, a);
  }

  static Float64List _rgbToXyz(List<double> p) {
    List<double> xyz(double x, double y) => [x / y, 1, (1 - x - y) / y];
    final r = xyz(p[0], p[1]);
    final g = xyz(p[2], p[3]);
    final bl = xyz(p[4], p[5]);
    // White always D65 so that white maps to white.
    final w = xyz(0.3127, 0.3290);
    final m = Float64List.fromList([
      r[0], g[0], bl[0], //
      r[1], g[1], bl[1],
      r[2], g[2], bl[2],
    ]);
    final s = _apply(_invert(m), w);
    for (var i = 0; i < 3; i++) {
      for (var j = 0; j < 3; j++) {
        m[i * 3 + j] *= s[j];
      }
    }
    return m;
  }

  static List<double> _apply(Float64List m, List<double> v) => [
    for (var i = 0; i < 3; i++)
      m[i * 3] * v[0] + m[i * 3 + 1] * v[1] + m[i * 3 + 2] * v[2],
  ];

  static Float64List _mul(Float64List a, Float64List b) {
    final out = Float64List(9);
    for (var i = 0; i < 3; i++) {
      for (var j = 0; j < 3; j++) {
        var s = 0.0;
        for (var k = 0; k < 3; k++) {
          s += a[i * 3 + k] * b[k * 3 + j];
        }
        out[i * 3 + j] = s;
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
