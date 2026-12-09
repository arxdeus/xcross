// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

const _intraPredAngle = [
  0, 0, 32, 26, 21, 17, 13, 9, 5, 2, 0, -2, -5, -9, -13, -17, -21, -26, //
  -32, -26, -21, -17, -13, -9, -5, -2, 0, 2, 5, 9, 13, 17, 21, 26, 32,
];

const _invAngle = [
  -4096, -1638, -910, -630, -482, -390, -315, -256, -315, -390, -482, //
  -630, -910, -1638, -4096,
];

/// Intra sample prediction (8.4.4.2) of an `n*n` block at ([x0], [y0]) in
/// [plane]. [left] holds p[-1][-1..2n-1] at index 0..2n and [top] holds
/// p[-1..2n-1][-1] at 0..2n (both index 0 is the corner); both are
/// substituted already and are filtered in place when applicable.
@internal
void hevcIntraPredict(
  Uint16List plane,
  int stride,
  int x0,
  int y0,
  int log2,
  int mode,
  Int32List left,
  Int32List top,
  Int32List ref, {
  required bool smoothing,
  required bool strong,
  required bool edgeFilters,
  required int bitDepth,
}) {
  final n = 1 << log2;
  final n2 = 2 * n;
  if (smoothing && mode != 1 && n != 4) {
    final minDist = (mode - 26).abs() < (mode - 10).abs()
        ? (mode - 26).abs()
        : (mode - 10).abs();
    final thres = n == 8 ? 7 : (n == 16 ? 1 : 0);
    if (minDist > thres) {
      final c = left[0];
      final threshold = 1 << (bitDepth - 5);
      if (strong &&
          n == 32 &&
          (c + top[n2] - 2 * top[n]).abs() < threshold &&
          (c + left[n2] - 2 * left[n]).abs() < threshold) {
        final l = left[n2];
        final t = top[n2];
        for (var i = 0; i < 63; i++) {
          left[i + 1] = ((63 - i) * c + (i + 1) * l + 32) >> 6;
          top[i + 1] = ((63 - i) * c + (i + 1) * t + 32) >> 6;
        }
      } else {
        var prevL = c;
        var prevT = c;
        final corner = (left[1] + 2 * c + top[1] + 2) >> 2;
        for (var i = 1; i < n2; i++) {
          final l = left[i];
          final t = top[i];
          left[i] = (prevL + 2 * l + left[i + 1] + 2) >> 2;
          top[i] = (prevT + 2 * t + top[i + 1] + 2) >> 2;
          prevL = l;
          prevT = t;
        }
        left[0] = corner;
        top[0] = corner;
      }
    }
  }
  final maxV = (1 << bitDepth) - 1;
  final base = y0 * stride + x0;
  if (mode == 0) {
    final shift = log2 + 1;
    final tr = top[n + 1];
    final bl = left[n + 1];
    for (var y = 0; y < n; y++) {
      final row = base + y * stride;
      for (var x = 0; x < n; x++) {
        plane[row + x] =
            ((n - 1 - x) * left[y + 1] +
                (x + 1) * tr +
                (n - 1 - y) * top[x + 1] +
                (y + 1) * bl +
                n) >>
            shift;
      }
    }
    return;
  }
  if (mode == 1) {
    var sum = n;
    for (var i = 1; i <= n; i++) {
      sum += left[i] + top[i];
    }
    final dc = sum >> (log2 + 1);
    for (var y = 0; y < n; y++) {
      plane.fillRange(base + y * stride, base + y * stride + n, dc);
    }
    if (edgeFilters) {
      plane[base] = (left[1] + 2 * dc + top[1] + 2) >> 2;
      for (var x = 1; x < n; x++) {
        plane[base + x] = (top[x + 1] + 3 * dc + 2) >> 2;
      }
      for (var y = 1; y < n; y++) {
        plane[base + y * stride] = (left[y + 1] + 3 * dc + 2) >> 2;
      }
    }
    return;
  }
  final angle = _intraPredAngle[mode];
  final vertical = mode >= 18;
  // ref[k + n] stores ref[k] of the spec, k in -n..2n.
  final main = vertical ? top : left;
  final side = vertical ? left : top;
  for (var k = 0; k <= n2; k++) {
    ref[k + n] = main[k];
  }
  if (angle < 0) {
    final last = (n * angle) >> 5;
    if (last < -1) {
      final inv = _invAngle[mode - 11];
      for (var k = last; k <= -1; k++) {
        ref[k + n] = side[(k * inv + 128) >> 8];
      }
    }
  }
  for (var j = 0; j < n; j++) {
    final pos = (j + 1) * angle;
    final idx = pos >> 5;
    final fact = pos & 31;
    for (var i = 0; i < n; i++) {
      final r = i + idx + 1 + n;
      final v = fact == 0
          ? ref[r]
          : ((32 - fact) * ref[r] + fact * ref[r + 1] + 16) >> 5;
      if (vertical) {
        plane[base + j * stride + i] = v;
      } else {
        plane[base + i * stride + j] = v;
      }
    }
  }
  if (edgeFilters && (mode == 26 || mode == 10)) {
    final c = left[0];
    for (var k = 0; k < n; k++) {
      final v = main[1] + ((side[k + 1] - c) >> 1);
      final clipped = v < 0 ? 0 : (v > maxV ? maxV : v);
      if (vertical) {
        plane[base + k * stride] = clipped;
      } else {
        plane[base + k] = clipped;
      }
    }
  }
}
