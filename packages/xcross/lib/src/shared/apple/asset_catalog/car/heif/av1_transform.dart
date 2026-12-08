// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_tables.dart';

/// AV1 inverse transforms (spec 7.13), written after the spec pseudo-code.
@internal
final class Av1InverseTransform {
  final Int32List _t = Int32List(64);
  final Int32List _copy = Int32List(64);

  /// Output of [inverse2d]: `h` rows of `w` residuals, row stride 64.
  final Int32List residual = Int32List(64 * 64);

  static int _cos128(int angle) {
    final a = angle & 255;
    if (a <= 64) return kCos128Lookup[a];
    if (a <= 128) return -kCos128Lookup[128 - a];
    if (a <= 192) return -kCos128Lookup[a - 128];
    return kCos128Lookup[256 - a];
  }

  static int _sin128(int angle) => _cos128(angle - 64);

  static int _brev(int numBits, int x) {
    var t = 0;
    for (var i = 0; i < numBits; i++) {
      final bit = (x >> i) & 1;
      t += bit << (numBits - 1 - i);
    }
    return t;
  }

  void _b(int a, int b, int angle, int flip) {
    final t = _t;
    final x = t[a] * _cos128(angle) - t[b] * _sin128(angle);
    final y = t[a] * _sin128(angle) + t[b] * _cos128(angle);
    final ra = (x + 2048) >> 12;
    final rb = (y + 2048) >> 12;
    if (flip == 0) {
      t[a] = ra;
      t[b] = rb;
    } else {
      t[a] = rb;
      t[b] = ra;
    }
  }

  void _h(int a0, int b0, int flip, int r) {
    final a = flip != 0 ? b0 : a0;
    final b = flip != 0 ? a0 : b0;
    final t = _t;
    final x = t[a];
    final y = t[b];
    final lo = -(1 << (r - 1));
    final hi = (1 << (r - 1)) - 1;
    var s = x + y;
    var d = x - y;
    if (s < lo) s = lo;
    if (s > hi) s = hi;
    if (d < lo) d = lo;
    if (d > hi) d = hi;
    t[a] = s;
    t[b] = d;
  }

  void _dct(int n, int r) {
    final n0 = 1 << n;
    final t = _t;
    final c = _copy;
    for (var i = 0; i < n0; i++) {
      c[i] = t[i];
    }
    for (var i = 0; i < n0; i++) {
      t[i] = c[_brev(n, i)];
    }
    if (n == 6) {
      for (var i = 0; i < 16; i++) {
        _b(32 + i, 63 - i, 63 - 4 * _brev(4, i), 0);
      }
    }
    if (n >= 5) {
      for (var i = 0; i < 8; i++) {
        _b(16 + i, 31 - i, 6 + (_brev(3, 7 - i) << 3), 0);
      }
    }
    if (n == 6) {
      for (var i = 0; i < 16; i++) {
        _h(32 + i * 2, 33 + i * 2, i & 1, r);
      }
    }
    if (n >= 4) {
      for (var i = 0; i < 4; i++) {
        _b(8 + i, 15 - i, 12 + (_brev(2, 3 - i) << 4), 0);
      }
    }
    if (n >= 5) {
      for (var i = 0; i < 8; i++) {
        _h(16 + 2 * i, 17 + 2 * i, i & 1, r);
      }
    }
    if (n == 6) {
      for (var i = 0; i < 4; i++) {
        for (var j = 0; j < 2; j++) {
          _b(62 - i * 4 - j, 33 + i * 4 + j, 60 - 16 * _brev(2, i) + 64 * j, 1);
        }
      }
    }
    if (n >= 3) {
      for (var i = 0; i < 2; i++) {
        _b(4 + i, 7 - i, 56 - 32 * i, 0);
      }
    }
    if (n >= 4) {
      for (var i = 0; i < 4; i++) {
        _h(8 + 2 * i, 9 + 2 * i, i & 1, r);
      }
    }
    if (n >= 5) {
      for (var i = 0; i < 2; i++) {
        for (var j = 0; j < 2; j++) {
          _b(30 - 4 * i - j, 17 + 4 * i + j, 24 + (j << 6) + ((1 - i) << 5), 1);
        }
      }
    }
    if (n == 6) {
      for (var i = 0; i < 8; i++) {
        for (var j = 0; j < 2; j++) {
          _h(32 + i * 4 + j, 35 + i * 4 - j, i & 1, r);
        }
      }
    }
    for (var i = 0; i < 2; i++) {
      _b(2 * i, 2 * i + 1, 32 + 16 * i, 1 - i);
    }
    if (n >= 3) {
      for (var i = 0; i < 2; i++) {
        _h(4 + 2 * i, 5 + 2 * i, i, r);
      }
    }
    if (n >= 4) {
      for (var i = 0; i < 2; i++) {
        _b(14 - i, 9 + i, 48 + 64 * i, 1);
      }
    }
    if (n >= 5) {
      for (var i = 0; i < 4; i++) {
        for (var j = 0; j < 2; j++) {
          _h(16 + 4 * i + j, 19 + 4 * i - j, i & 1, r);
        }
      }
    }
    if (n == 6) {
      for (var i = 0; i < 2; i++) {
        for (var j = 0; j < 4; j++) {
          _b(61 - i * 8 - j, 34 + i * 8 + j, 56 - i * 32 + (j >> 1) * 64, 1);
        }
      }
    }
    for (var i = 0; i < 2; i++) {
      _h(i, 3 - i, 0, r);
    }
    if (n >= 3) _b(6, 5, 32, 1);
    if (n >= 4) {
      for (var i = 0; i < 2; i++) {
        for (var j = 0; j < 2; j++) {
          _h(8 + 4 * i + j, 11 + 4 * i - j, i, r);
        }
      }
    }
    if (n >= 5) {
      for (var i = 0; i < 4; i++) {
        _b(29 - i, 18 + i, 48 + (i >> 1) * 64, 1);
      }
    }
    if (n == 6) {
      for (var i = 0; i < 4; i++) {
        for (var j = 0; j < 4; j++) {
          _h(32 + 8 * i + j, 39 + 8 * i - j, i & 1, r);
        }
      }
    }
    if (n >= 3) {
      for (var i = 0; i < 4; i++) {
        _h(i, 7 - i, 0, r);
      }
    }
    if (n >= 4) {
      for (var i = 0; i < 2; i++) {
        _b(13 - i, 10 + i, 32, 1);
      }
    }
    if (n >= 5) {
      for (var i = 0; i < 2; i++) {
        for (var j = 0; j < 4; j++) {
          _h(16 + i * 8 + j, 23 + i * 8 - j, i, r);
        }
      }
    }
    if (n == 6) {
      for (var i = 0; i < 8; i++) {
        _b(59 - i, 36 + i, i < 4 ? 48 : 112, 1);
      }
    }
    if (n >= 4) {
      for (var i = 0; i < 8; i++) {
        _h(i, 15 - i, 0, r);
      }
    }
    if (n >= 5) {
      for (var i = 0; i < 4; i++) {
        _b(27 - i, 20 + i, 32, 1);
      }
    }
    if (n == 6) {
      for (var i = 0; i < 8; i++) {
        _h(32 + i, 47 - i, 0, r);
        _h(48 + i, 63 - i, 1, r);
      }
    }
    if (n >= 5) {
      for (var i = 0; i < 16; i++) {
        _h(i, 31 - i, 0, r);
      }
    }
    if (n == 6) {
      for (var i = 0; i < 8; i++) {
        _b(55 - i, 40 + i, 32, 1);
      }
    }
    if (n == 6) {
      for (var i = 0; i < 32; i++) {
        _h(i, 63 - i, 0, r);
      }
    }
  }

  void _adstInPerm(int n) {
    final n0 = 1 << n;
    final t = _t;
    final c = _copy;
    for (var i = 0; i < n0; i++) {
      c[i] = t[i];
    }
    for (var i = 0; i < n0; i++) {
      final idx = (i & 1) != 0 ? i - 1 : n0 - i - 1;
      t[i] = c[idx];
    }
  }

  void _adstOutPerm(int n) {
    final n0 = 1 << n;
    final t = _t;
    final c = _copy;
    for (var i = 0; i < n0; i++) {
      c[i] = t[i];
    }
    for (var i = 0; i < n0; i++) {
      final a = (i >> 3) & 1;
      final b = ((i >> 2) & 1) ^ ((i >> 3) & 1);
      final cc = ((i >> 1) & 1) ^ ((i >> 2) & 1);
      final d = (i & 1) ^ ((i >> 1) & 1);
      final idx = ((d << 3) | (cc << 2) | (b << 1) | a) >> (4 - n);
      t[i] = (i & 1) != 0 ? -c[idx] : c[idx];
    }
  }

  void _adst4() {
    final t = _t;
    var s0 = 1321 * t[0];
    var s1 = 2482 * t[0];
    var s2 = 3344 * t[1];
    var s3 = 3803 * t[2];
    final s4 = 1321 * t[2];
    final s5 = 2482 * t[3];
    final s6 = 3803 * t[3];
    final a7 = t[0] - t[2];
    final b7 = a7 + t[3];
    s0 = s0 + s3;
    s1 = s1 - s4;
    s3 = s2;
    s2 = 3344 * b7;
    s0 = s0 + s5;
    s1 = s1 - s6;
    final x0 = s0 + s3;
    final x1 = s1 + s3;
    final x2 = s2;
    final x3 = s0 + s1 - s3;
    t[0] = (x0 + 2048) >> 12;
    t[1] = (x1 + 2048) >> 12;
    t[2] = (x2 + 2048) >> 12;
    t[3] = (x3 + 2048) >> 12;
  }

  void _adst8(int r) {
    _adstInPerm(3);
    for (var i = 0; i < 4; i++) {
      _b(2 * i, 2 * i + 1, 60 - 16 * i, 1);
    }
    for (var i = 0; i < 4; i++) {
      _h(i, 4 + i, 0, r);
    }
    for (var i = 0; i < 2; i++) {
      _b(4 + 3 * i, 5 + i, 48 - 32 * i, 1);
    }
    for (var i = 0; i < 2; i++) {
      for (var j = 0; j < 2; j++) {
        _h(4 * j + i, 2 + 4 * j + i, 0, r);
      }
    }
    for (var i = 0; i < 2; i++) {
      _b(2 + 4 * i, 3 + 4 * i, 32, 1);
    }
    _adstOutPerm(3);
  }

  void _adst16(int r) {
    _adstInPerm(4);
    for (var i = 0; i < 8; i++) {
      _b(2 * i, 2 * i + 1, 62 - 8 * i, 1);
    }
    for (var i = 0; i < 8; i++) {
      _h(i, 8 + i, 0, r);
    }
    for (var i = 0; i < 2; i++) {
      _b(8 + 2 * i, 9 + 2 * i, 56 - 32 * i, 1);
      _b(13 + 2 * i, 12 + 2 * i, 8 + 32 * i, 1);
    }
    for (var i = 0; i < 4; i++) {
      for (var j = 0; j < 2; j++) {
        _h(8 * j + i, 4 + 8 * j + i, 0, r);
      }
    }
    for (var i = 0; i < 2; i++) {
      for (var j = 0; j < 2; j++) {
        _b(4 + 8 * j + 3 * i, 5 + 8 * j + i, 48 - 32 * i, 1);
      }
    }
    for (var i = 0; i < 2; i++) {
      for (var j = 0; j < 4; j++) {
        _h(4 * j + i, 2 + 4 * j + i, 0, r);
      }
    }
    for (var i = 0; i < 4; i++) {
      _b(2 + 4 * i, 3 + 4 * i, 32, 1);
    }
    _adstOutPerm(4);
  }

  void _adst(int n, int r) {
    if (n == 2) {
      _adst4();
    } else if (n == 3) {
      _adst8(r);
    } else {
      _adst16(r);
    }
  }

  void _identity(int n) {
    final t = _t;
    final n0 = 1 << n;
    for (var i = 0; i < n0; i++) {
      switch (n) {
        case 2:
          t[i] = (t[i] * 5793 + 2048) >> 12;
        case 3:
          t[i] = t[i] * 2;
        case 4:
          t[i] = (t[i] * 11586 + 2048) >> 12;
        default:
          t[i] = t[i] * 4;
      }
    }
  }

  void _wht(int shift) {
    final t = _t;
    var a = t[0] >> shift;
    var c = t[1] >> shift;
    var d = t[2] >> shift;
    var b = t[3] >> shift;
    a += c;
    d -= b;
    final e = (a - d) >> 1;
    b = e - b;
    c = e - c;
    a -= b;
    d += c;
    t[0] = a;
    t[1] = b;
    t[2] = c;
    t[3] = d;
  }

  // Row kind for each tx type: 0 DCT, 1 ADST, 2 identity.
  static const _rowKind = [0, 0, 1, 1, 0, 1, 1, 1, 1, 2, 2, 0, 2, 1, 2, 1];
  static const _colKind = [0, 1, 0, 1, 1, 0, 1, 1, 1, 2, 0, 2, 1, 2, 1, 2];

  /// 2D inverse transform of [dequant] (row stride 64, at most 32x32
  /// non-zero) for [txSz] and [txType] into [residual].
  void inverse2d(
    Int32List dequant,
    int txSz,
    int txType,
    int bitDepth, {
    required bool lossless,
  }) {
    final log2W = kTxWidthLog2[txSz];
    final log2H = kTxHeightLog2[txSz];
    final w = 1 << log2W;
    final h = 1 << log2H;
    final rowShift = lossless ? 0 : kTransformRowShift[txSz];
    final colShift = lossless ? 0 : 4;
    final rowClamp = bitDepth + 8;
    final colClamp = bitDepth + 6 > 16 ? bitDepth + 6 : 16;
    final colLo = -(1 << (colClamp - 1));
    final colHi = (1 << (colClamp - 1)) - 1;
    final rowKind = _rowKind[txType];
    final colKind = _colKind[txType];
    final t = _t;
    final res = residual;
    final rect = (log2W - log2H).abs() == 1;
    final rowRound = rowShift > 0 ? 1 << (rowShift - 1) : 0;
    for (var i = 0; i < h; i++) {
      var any = false;
      for (var j = 0; j < w; j++) {
        final v = (i < 32 && j < 32) ? dequant[i * 64 + j] : 0;
        t[j] = v;
        if (v != 0) any = true;
      }
      if (!any && !lossless) {
        for (var j = 0; j < w; j++) {
          res[i * 64 + j] = 0;
        }
        continue;
      }
      if (rect) {
        for (var j = 0; j < w; j++) {
          t[j] = (t[j] * 2896 + 2048) >> 12;
        }
      }
      if (lossless) {
        _wht(2);
      } else if (rowKind == 0) {
        _dct(log2W, rowClamp);
      } else if (rowKind == 1) {
        _adst(log2W, rowClamp);
      } else {
        _identity(log2W);
      }
      for (var j = 0; j < w; j++) {
        var v = (t[j] + rowRound) >> rowShift;
        if (v < colLo) v = colLo;
        if (v > colHi) v = colHi;
        res[i * 64 + j] = v;
      }
    }
    final colRound = colShift > 0 ? 1 << (colShift - 1) : 0;
    for (var j = 0; j < w; j++) {
      for (var i = 0; i < h; i++) {
        t[i] = res[i * 64 + j];
      }
      if (lossless) {
        _wht(0);
      } else if (colKind == 0) {
        _dct(log2H, colClamp);
      } else if (colKind == 1) {
        _adst(log2H, colClamp);
      } else {
        _identity(log2H);
      }
      for (var i = 0; i < h; i++) {
        res[i * 64 + j] = (t[i] + colRound) >> colShift;
      }
    }
  }
}
