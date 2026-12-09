// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

/// cos(m*pi/64) * 64 * sqrt(2) as tabulated by the HEVC transform matrix.
const _cosTab = [
  64, 90, 90, 90, 89, 88, 87, 85, 83, 82, 80, 78, 75, 73, 70, 67, 64, //
  61, 57, 54, 50, 46, 43, 38, 36, 31, 25, 22, 18, 13, 9, 4, 0,
];

/// transMatrix (8.6.4.2) of the 32-point DCT, `[k * 32 + n]`.
final Int32List _dct32 = () {
  final m = Int32List(32 * 32);
  for (var k = 0; k < 32; k++) {
    for (var n = 0; n < 32; n++) {
      final a = (k * (2 * n + 1)) % 128;
      int v;
      if (a <= 32) {
        v = _cosTab[a];
      } else if (a <= 64) {
        v = -_cosTab[64 - a];
      } else if (a <= 96) {
        v = -_cosTab[a - 64];
      } else {
        v = _cosTab[128 - a];
      }
      m[k * 32 + n] = v;
    }
  }
  return m;
}();

final List<Int32List> _dctBySize = List.generate(4, (i) {
  final n = 4 << i;
  final step = 32 ~/ n;
  final m = Int32List(n * n);
  for (var k = 0; k < n; k++) {
    for (var j = 0; j < n; j++) {
      m[k * n + j] = _dct32[k * step * 32 + j];
    }
  }
  return m;
});

final Int32List _dst4 = Int32List.fromList(const [
  29, 55, 74, 84, 74, 74, 0, -74, 84, -29, -74, 55, 55, -84, 74, -29, //
]);

/// Two-stage inverse transform (8.6.4.2) of the row-major `n*n` block
/// [coeffs] (`[y * n + x]`) in place; [tmp] must hold `n*n` ints.
@internal
void hevcInverseTransform(
  Int32List coeffs,
  int log2,
  int bdShift,
  Int32List tmp, {
  required bool dst,
}) {
  final n = 1 << log2;
  final m = dst ? _dst4 : _dctBySize[log2 - 2];
  // Last row / column containing nonzero input bounds the sums.
  var maxRow = -1;
  var maxCol = -1;
  for (var y = 0; y < n; y++) {
    for (var x = 0; x < n; x++) {
      if (coeffs[y * n + x] != 0) {
        if (y > maxRow) maxRow = y;
        if (x > maxCol) maxCol = x;
      }
    }
  }
  if (maxRow < 0) {
    coeffs.fillRange(0, n * n, 0);
    return;
  }
  // Vertical: tmp[y][x] = clip((sum_j M[j][y] * c[j][x] + 64) >> 7).
  for (var x = 0; x <= maxCol; x++) {
    for (var y = 0; y < n; y++) {
      var s = 0;
      for (var j = 0; j <= maxRow; j++) {
        s += m[j * n + y] * coeffs[j * n + x];
      }
      s = (s + 64) >> 7;
      tmp[y * n + x] = s < -32768 ? -32768 : (s > 32767 ? 32767 : s);
    }
  }
  final rnd = 1 << (bdShift - 1);
  for (var y = 0; y < n; y++) {
    final row = y * n;
    for (var x = 0; x < n; x++) {
      var s = 0;
      for (var j = 0; j <= maxCol; j++) {
        s += m[j * n + x] * tmp[row + j];
      }
      coeffs[row + x] = (s + rnd) >> bdShift;
    }
  }
}
