// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

/// One decoded AV1 plane, row-major with [stride] samples per row.
@internal
final class Av1Plane {
  Av1Plane(this.width, this.height)
    : stride = width,
      data = Uint16List(width * height);

  Av1Plane._copy(Av1Plane p)
    : width = p.width,
      height = p.height,
      stride = p.stride,
      data = Uint16List.fromList(p.data);

  final int width;
  final int height;
  final int stride;
  final Uint16List data;
}

/// Frame-level inputs of the CDEF, superres and loop restoration processes
/// (AV1 spec 7.15 to 7.17).
@internal
final class Av1PostFilterParams {
  Av1PostFilterParams({
    required this.bitDepth,
    required this.subX,
    required this.subY,
    required this.numPlanes,
    required this.miRows,
    required this.miCols,
    required this.frameWidth,
    required this.frameHeight,
    int? upscaledWidth,
    this.useSuperres = false,
    this.superresDenom = 8,
    this.cdefEnabled = false,
    this.cdefDamping = 3,
    this.cdefYPri = const [0, 0, 0, 0, 0, 0, 0, 0],
    this.cdefYSec = const [0, 0, 0, 0, 0, 0, 0, 0],
    this.cdefUvPri = const [0, 0, 0, 0, 0, 0, 0, 0],
    this.cdefUvSec = const [0, 0, 0, 0, 0, 0, 0, 0],
    Int8List? cdefIdx,
    Uint8List? skip,
    this.frameRestorationType = const [0, 0, 0],
    this.loopRestorationSize = const [256, 256, 256],
    this.lrType = const [],
    this.lrWiener = const [],
    this.lrSgrSet = const [],
    this.lrSgrXqd = const [],
  }) : upscaledWidth = upscaledWidth ?? frameWidth,
       cdefIdx = cdefIdx ?? Int8List(0),
       skip = skip ?? Uint8List(0);

  final int bitDepth;
  final int subX;
  final int subY;
  final int numPlanes;
  final int miRows;
  final int miCols;
  final int frameWidth;
  final int frameHeight;
  final int upscaledWidth;
  final bool useSuperres;
  final int superresDenom;

  /// False when CodedLossless, allow_intrabc or !enable_cdef.
  final bool cdefEnabled;
  final int cdefDamping;

  /// Strengths per cdef_idx; secondary strengths already map 3 to 4.
  final List<int> cdefYPri;
  final List<int> cdefYSec;
  final List<int> cdefUvPri;
  final List<int> cdefUvSec;

  /// Per 64x64 luma block, `[(miRow >> 4) * cdefStride + (miCol >> 4)]`,
  /// -1 = off.
  final Int8List cdefIdx;
  int get cdefStride => (miCols + 15) >> 4;

  /// Per MI `[miRow * miCols + miCol]`, 1 = skip.
  final Uint8List skip;

  /// Per plane: 0 none, 1 wiener, 2 sgrproj, 3 switchable.
  final List<int> frameRestorationType;
  final List<int> loopRestorationSize;

  /// Per plane, `[unitRow * unitCols + unitCol]`: 0 none, 1 wiener,
  /// 2 sgrproj.
  final List<Uint8List> lrType;

  /// Per plane, 6 per unit: vertical (pass 0) c0..c2, horizontal c0..c2.
  final List<Int8List> lrWiener;
  final List<Uint8List> lrSgrSet;

  /// Per plane, 2 per unit.
  final List<Int16List> lrSgrXqd;

  int planeSubX(int plane) => plane == 0 ? 0 : subX;
  int planeSubY(int plane) => plane == 0 ? 0 : subY;

  static int countUnits(int unitSize, int frameSize) {
    final n = (frameSize + (unitSize >> 1)) ~/ unitSize;
    return n < 1 ? 1 : n;
  }
}

/// Applies CDEF, superres upscaling and loop restoration to the deblocked
/// [planes] bit-exactly as AV1 spec 7.15-7.17 describes. Returns the final
/// planes (the input objects when nothing applies).
@internal
List<Av1Plane> av1PostFilter(List<Av1Plane> planes, Av1PostFilterParams p) {
  final cdef = p.cdefEnabled ? Av1Cdef(p).apply(planes) : planes;
  final upCdef = p.useSuperres ? av1Upscale(cdef, p) : cdef;
  final usesLr = [
    for (var i = 0; i < p.numPlanes; i++) p.frameRestorationType[i] != 0,
  ].any((e) => e);
  if (!usesLr) return upCdef;
  final upCurr = !p.useSuperres
      ? planes
      : identical(cdef, planes)
      ? upCdef
      : av1Upscale(planes, p);
  return Av1LoopRestoration(p, upCurr, upCdef).apply();
}

// ---------------------------------------------------------------------------
// 7.15 CDEF.

const _cdefUvDir = [
  [
    [0, 1, 2, 3, 4, 5, 6, 7],
    [1, 2, 2, 2, 3, 4, 6, 0],
  ],
  [
    [7, 0, 2, 4, 5, 6, 6, 6],
    [0, 1, 2, 3, 4, 5, 6, 7],
  ],
];

const _divTable = [0, 840, 420, 280, 210, 168, 140, 120, 105];

/// Cdef_Directions[dir][k] = (dy, dx).
const _cdefDirections = [
  [-1, 1, -2, 2],
  [0, 1, -1, 2],
  [0, 1, 0, 2],
  [0, 1, 1, 2],
  [1, 1, 2, 2],
  [1, 0, 2, 1],
  [1, 0, 2, 0],
  [1, 0, 2, -1],
];

const _cdefPriTaps = [
  [4, 2],
  [3, 3],
];
const _cdefSecTaps = [2, 1];

int _floorLog2(int value) {
  var x = value;
  var s = 0;
  while (x > 1) {
    x >>= 1;
    s++;
  }
  return s;
}

/// The CDEF process (spec 7.15).
@internal
final class Av1Cdef {
  Av1Cdef(this.p);

  final Av1PostFilterParams p;
  late List<Av1Plane> _in;
  late List<Av1Plane> _out;

  List<Av1Plane> apply(List<Av1Plane> planes) {
    _in = planes;
    _out = [for (final pl in planes) Av1Plane._copy(pl)];
    for (var r = 0; r < p.miRows; r += 2) {
      for (var c = 0; c < p.miCols; c += 2) {
        final idx = p.cdefIdx[(r >> 4) * p.cdefStride + (c >> 4)];
        if (idx == -1) continue;
        _block(r, c, idx);
      }
    }
    return _out;
  }

  bool _skip(int r, int c) => p.skip[r * p.miCols + c] != 0;

  void _block(int r, int c, int idx) {
    final coeffShift = p.bitDepth - 8;
    final skip =
        _skip(r, c) &&
        _skip(r + 1, c) &&
        _skip(r, c + 1) &&
        _skip(r + 1, c + 1);
    if (skip) return;
    final (yDir, variance) = direction(r, c);
    var priStr = p.cdefYPri[idx] << coeffShift;
    var secStr = p.cdefYSec[idx] << coeffShift;
    var dir = priStr == 0 ? 0 : yDir;
    final varStr = (variance >> 6) != 0
        ? (_floorLog2(variance >> 6) < 12 ? _floorLog2(variance >> 6) : 12)
        : 0;
    priStr = variance != 0 ? (priStr * (4 + varStr) + 8) >> 4 : 0;
    var damping = p.cdefDamping + coeffShift;
    _filter(0, r, c, priStr, secStr, damping, dir);
    if (p.numPlanes == 1) return;
    priStr = p.cdefUvPri[idx] << coeffShift;
    secStr = p.cdefUvSec[idx] << coeffShift;
    dir = priStr == 0 ? 0 : _cdefUvDir[p.subX][p.subY][yDir];
    damping = p.cdefDamping + coeffShift - 1;
    _filter(1, r, c, priStr, secStr, damping, dir);
    _filter(2, r, c, priStr, secStr, damping, dir);
  }

  /// CDEF direction process (7.15.2): (yDir, var).
  (int, int) direction(int r, int c) {
    final cost = List<int>.filled(8, 0);
    final partial = List.generate(8, (_) => List<int>.filled(15, 0));
    final x0 = c << 2;
    final y0 = r << 2;
    final plane = _in[0];
    final shift = p.bitDepth - 8;
    for (var i = 0; i < 8; i++) {
      final row = (y0 + i) * plane.stride + x0;
      for (var j = 0; j < 8; j++) {
        final x = (plane.data[row + j] >> shift) - 128;
        partial[0][i + j] += x;
        partial[1][i + j ~/ 2] += x;
        partial[2][i] += x;
        partial[3][3 + i - j ~/ 2] += x;
        partial[4][7 + i - j] += x;
        partial[5][3 - i ~/ 2 + j] += x;
        partial[6][j] += x;
        partial[7][i ~/ 2 + j] += x;
      }
    }
    for (var i = 0; i < 8; i++) {
      cost[2] += partial[2][i] * partial[2][i];
      cost[6] += partial[6][i] * partial[6][i];
    }
    cost[2] *= _divTable[8];
    cost[6] *= _divTable[8];
    for (var i = 0; i < 7; i++) {
      cost[0] +=
          (partial[0][i] * partial[0][i] +
              partial[0][14 - i] * partial[0][14 - i]) *
          _divTable[i + 1];
      cost[4] +=
          (partial[4][i] * partial[4][i] +
              partial[4][14 - i] * partial[4][14 - i]) *
          _divTable[i + 1];
    }
    cost[0] += partial[0][7] * partial[0][7] * _divTable[8];
    cost[4] += partial[4][7] * partial[4][7] * _divTable[8];
    for (var i = 1; i < 8; i += 2) {
      for (var j = 0; j < 5; j++) {
        cost[i] += partial[i][3 + j] * partial[i][3 + j];
      }
      cost[i] *= _divTable[8];
      for (var j = 0; j < 3; j++) {
        cost[i] +=
            (partial[i][j] * partial[i][j] +
                partial[i][10 - j] * partial[i][10 - j]) *
            _divTable[2 * j + 2];
      }
    }
    var bestCost = 0;
    var yDir = 0;
    for (var i = 0; i < 8; i++) {
      if (cost[i] > bestCost) {
        bestCost = cost[i];
        yDir = i;
      }
    }
    return (yDir, (bestCost - cost[(yDir + 4) & 7]) >> 10);
  }

  static int _constrain(int diff, int threshold, int damping) {
    if (threshold == 0) return 0;
    final adj = damping - _floorLog2(threshold);
    final dampingAdj = adj < 0 ? 0 : adj;
    final a = diff.abs();
    var v = threshold - (a >> dampingAdj);
    if (v < 0) v = 0;
    if (v > a) v = a;
    return diff < 0 ? -v : v;
  }

  void _filter(
    int plane,
    int r,
    int c,
    int priStr,
    int secStr,
    int damping,
    int dir,
  ) {
    final coeffShift = p.bitDepth - 8;
    final subX = p.planeSubX(plane);
    final subY = p.planeSubY(plane);
    final x0 = (c * 4) >> subX;
    final y0 = (r * 4) >> subY;
    final w = 8 >> subX;
    final h = 8 >> subY;
    final src = _in[plane];
    final dst = _out[plane];
    final priTaps = _cdefPriTaps[(priStr >> coeffShift) & 1];
    final d0 = _cdefDirections[dir];
    final d1 = _cdefDirections[(dir - 2) & 7];
    final d2 = _cdefDirections[(dir + 2) & 7];
    for (var i = 0; i < h; i++) {
      for (var j = 0; j < w; j++) {
        var sum = 0;
        final x = src.data[(y0 + i) * src.stride + x0 + j];
        var max = x;
        var min = x;
        for (var k = 0; k < 2; k++) {
          for (var sign = -1; sign <= 1; sign += 2) {
            for (var t = 0; t < 3; t++) {
              final d = t == 0 ? d0 : (t == 1 ? d1 : d2);
              final yy = y0 + i + sign * d[k * 2];
              final xx = x0 + j + sign * d[k * 2 + 1];
              final candR = (yy << subY) >> 2;
              final candC = (xx << subX) >> 2;
              if (candR < 0 ||
                  candR >= p.miRows ||
                  candC < 0 ||
                  candC >= p.miCols) {
                continue;
              }
              final s = src.data[yy * src.stride + xx];
              if (t == 0) {
                sum += priTaps[k] * _constrain(s - x, priStr, damping);
              } else {
                sum += _cdefSecTaps[k] * _constrain(s - x, secStr, damping);
              }
              if (s > max) max = s;
              if (s < min) min = s;
            }
          }
        }
        var v = x + ((8 + sum - (sum < 0 ? 1 : 0)) >> 4);
        if (v < min) v = min;
        if (v > max) v = max;
        dst.data[(y0 + i) * dst.stride + x0 + j] = v;
      }
    }
  }
}

// ---------------------------------------------------------------------------
// 7.16 Upscaling.

const _upscaleFilter = [
  [0, 0, 0, 128, 0, 0, 0, 0], [0, 0, -1, 128, 2, -1, 0, 0], //
  [0, 1, -3, 127, 4, -2, 1, 0], [0, 1, -4, 127, 6, -3, 1, 0],
  [0, 2, -6, 126, 8, -3, 1, 0], [0, 2, -7, 125, 11, -4, 1, 0],
  [-1, 2, -8, 125, 13, -5, 2, 0], [-1, 3, -9, 124, 15, -6, 2, 0],
  [-1, 3, -10, 123, 18, -6, 2, -1], [-1, 3, -11, 122, 20, -7, 3, -1],
  [-1, 4, -12, 121, 22, -8, 3, -1], [-1, 4, -13, 120, 25, -9, 3, -1],
  [-1, 4, -14, 118, 28, -9, 3, -1], [-1, 4, -15, 117, 30, -10, 4, -1],
  [-1, 5, -16, 116, 32, -11, 4, -1], [-1, 5, -16, 114, 35, -12, 4, -1],
  [-1, 5, -17, 112, 38, -12, 4, -1], [-1, 5, -18, 111, 40, -13, 5, -1],
  [-1, 5, -18, 109, 43, -14, 5, -1], [-1, 6, -19, 107, 45, -14, 5, -1],
  [-1, 6, -19, 105, 48, -15, 5, -1], [-1, 6, -19, 103, 51, -16, 5, -1],
  [-1, 6, -20, 101, 53, -16, 6, -1], [-1, 6, -20, 99, 56, -17, 6, -1],
  [-1, 6, -20, 97, 58, -17, 6, -1], [-1, 6, -20, 95, 61, -18, 6, -1],
  [-2, 7, -20, 93, 64, -18, 6, -2], [-2, 7, -20, 91, 66, -19, 6, -1],
  [-2, 7, -20, 88, 69, -19, 6, -1], [-2, 7, -20, 86, 71, -19, 6, -1],
  [-2, 7, -20, 84, 74, -20, 7, -2], [-2, 7, -20, 81, 76, -20, 7, -1],
  [-2, 7, -20, 79, 79, -20, 7, -2], [-1, 7, -20, 76, 81, -20, 7, -2],
  [-2, 7, -20, 74, 84, -20, 7, -2], [-1, 6, -19, 71, 86, -20, 7, -2],
  [-1, 6, -19, 69, 88, -20, 7, -2], [-1, 6, -19, 66, 91, -20, 7, -2],
  [-2, 6, -18, 64, 93, -20, 7, -2], [-1, 6, -18, 61, 95, -20, 6, -1],
  [-1, 6, -17, 58, 97, -20, 6, -1], [-1, 6, -17, 56, 99, -20, 6, -1],
  [-1, 6, -16, 53, 101, -20, 6, -1], [-1, 5, -16, 51, 103, -19, 6, -1],
  [-1, 5, -15, 48, 105, -19, 6, -1], [-1, 5, -14, 45, 107, -19, 6, -1],
  [-1, 5, -14, 43, 109, -18, 5, -1], [-1, 5, -13, 40, 111, -18, 5, -1],
  [-1, 4, -12, 38, 112, -17, 5, -1], [-1, 4, -12, 35, 114, -16, 5, -1],
  [-1, 4, -11, 32, 116, -16, 5, -1], [-1, 4, -10, 30, 117, -15, 4, -1],
  [-1, 3, -9, 28, 118, -14, 4, -1], [-1, 3, -9, 25, 120, -13, 4, -1],
  [-1, 3, -8, 22, 121, -12, 4, -1], [-1, 3, -7, 20, 122, -11, 3, -1],
  [-1, 2, -6, 18, 123, -10, 3, -1], [0, 2, -6, 15, 124, -9, 3, -1],
  [0, 2, -5, 13, 125, -8, 2, -1], [0, 1, -4, 11, 125, -7, 2, 0],
  [0, 1, -3, 8, 126, -6, 2, 0], [0, 1, -3, 6, 127, -4, 1, 0],
  [0, 1, -2, 4, 127, -3, 1, 0], [0, 0, -1, 2, 128, -1, 0, 0],
];

int _round2(int x, int n) => n == 0 ? x : (x + (1 << (n - 1))) >> n;

/// The upscaling process (spec 7.16). Output planes are
/// `Round2(UpscaledWidth, subX)` wide and as high as the input planes.
@internal
List<Av1Plane> av1Upscale(List<Av1Plane> frame, Av1PostFilterParams p) {
  const scaleBits = 14;
  const scaleMask = (1 << 14) - 1;
  const extraBits = 8;
  final maxV = (1 << p.bitDepth) - 1;
  final out = <Av1Plane>[];
  for (var plane = 0; plane < p.numPlanes; plane++) {
    final subX = p.planeSubX(plane);
    final subY = p.planeSubY(plane);
    final downW = _round2(p.frameWidth, subX);
    final upW = _round2(p.upscaledWidth, subX);
    final planeH = _round2(p.frameHeight, subY);
    final stepX = ((downW << scaleBits) + (upW ~/ 2)) ~/ upW;
    final err = upW * stepX - (downW << scaleBits);
    var initialSubpelX =
        _cdiv(-((upW - downW) << (scaleBits - 1)) + upW ~/ 2, upW) +
        (1 << (extraBits - 1)) -
        _cdiv(err, 2);
    initialSubpelX &= scaleMask;
    final miW = p.miCols >> subX;
    final maxX = miW * 4 - 1;
    final src = frame[plane];
    final dst = Av1Plane(upW, src.height);
    for (var y = 0; y < planeH; y++) {
      final row = y * src.stride;
      for (var x = 0; x < upW; x++) {
        final srcX = -(1 << scaleBits) + initialSubpelX + x * stepX;
        final srcXPx = srcX >> scaleBits;
        final filter = _upscaleFilter[(srcX & scaleMask) >> extraBits];
        var sum = 0;
        for (var k = 0; k < 8; k++) {
          var sx = srcXPx + k - 3;
          if (sx < 0) sx = 0;
          if (sx > maxX) sx = maxX;
          sum += src.data[row + sx] * filter[k];
        }
        final v = _round2(sum, 7);
        dst.data[y * dst.stride + x] = v < 0 ? 0 : (v > maxV ? maxV : v);
      }
    }
    out.add(dst);
  }
  return out;
}

/// C-style division truncating towards zero (the spec's `/`).
int _cdiv(int a, int b) => a ~/ b;

// ---------------------------------------------------------------------------
// 7.17 Loop restoration.

const _sgrParams = [
  [2, 12, 1, 4], [2, 15, 1, 6], [2, 18, 1, 8], [2, 21, 1, 9], //
  [2, 24, 1, 10], [2, 29, 1, 11], [2, 36, 1, 12], [2, 45, 1, 13],
  [2, 56, 1, 14], [2, 68, 1, 15], [0, 0, 1, 5], [0, 0, 1, 8],
  [0, 0, 1, 11], [0, 0, 1, 14], [2, 30, 0, 0], [2, 75, 0, 0],
];

/// The loop restoration process (spec 7.17), run per stripe and per
/// restoration unit (equivalent to the spec's 4x4 block walk, see its
/// note on larger blocks).
@internal
final class Av1LoopRestoration {
  Av1LoopRestoration(this.p, this.curr, this.cdef);

  final Av1PostFilterParams p;

  /// UpscaledCurrFrame and UpscaledCdefFrame.
  final List<Av1Plane> curr;
  final List<Av1Plane> cdef;

  // Padded source window for the current stripe: rows
  // [_top, _top + _rows), columns [-_pad, planeW + _pad).
  static const _pad = 4;
  Int32List _src = Int32List(0);
  int _top = 0;
  int _srcStride = 0;

  List<Av1Plane> apply() {
    final out = [for (final pl in cdef) Av1Plane._copy(pl)];
    for (var plane = 0; plane < p.numPlanes; plane++) {
      if (p.frameRestorationType[plane] == 0) continue;
      _plane(plane, out[plane]);
    }
    return out;
  }

  void _plane(int plane, Av1Plane out) {
    final subX = p.planeSubX(plane);
    final subY = p.planeSubY(plane);
    final unitSize = p.loopRestorationSize[plane];
    final planeW = _round2(p.upscaledWidth, subX);
    final planeH = _round2(p.frameHeight, subY);
    final unitRows = Av1PostFilterParams.countUnits(unitSize, planeH);
    final unitCols = Av1PostFilterParams.countUnits(unitSize, planeW);
    final stripeH = 64 >> subY;
    for (var stripe = 0; ; stripe++) {
      final stripeStart = (-8 + stripe * 64) >> subY;
      final stripeEnd = stripeStart + stripeH - 1;
      if (stripeStart > planeH - 1) break;
      final y0 = stripeStart < 0 ? 0 : stripeStart;
      final y1 = stripeEnd < planeH - 1 ? stripeEnd : planeH - 1;
      if (y0 > y1) continue;
      // All rows of a stripe share one unit row: (lumaRow + 8) >> subY
      // lies in [stripe * 64, stripe * 64 + 64) >> subY.
      var unitRow = ((stripe * 64) >> subY) ~/ unitSize;
      if (unitRow > unitRows - 1) unitRow = unitRows - 1;
      _fillSource(plane, planeW, planeH, y0, y1, stripeStart, stripeEnd);
      for (var unitCol = 0; unitCol < unitCols; unitCol++) {
        final x0 = unitCol * unitSize;
        if (x0 >= planeW) break;
        var x1 = unitCol == unitCols - 1 ? planeW : x0 + unitSize;
        if (x1 > planeW) x1 = planeW;
        final unit = unitRow * unitCols + unitCol;
        switch (p.lrType[plane][unit]) {
          case 1:
            _wiener(plane, unit, out, x0, y0, x1 - x0, y1 - y0 + 1);
          case 2:
            _selfGuided(plane, unit, out, x0, y0, x1 - x0, y1 - y0 + 1);
        }
      }
    }
  }

  /// Fills the stripe window with get_source_sample (7.17.6) results for
  /// rows y0 - 4 .. y1 + 4 and columns -_pad .. planeW + _pad - 1.
  void _fillSource(
    int plane,
    int planeW,
    int planeH,
    int y0,
    int y1,
    int stripeStart,
    int stripeEnd,
  ) {
    _top = y0 - 4;
    final rows = y1 - y0 + 9;
    _srcStride = planeW + 2 * _pad;
    if (_src.length < rows * _srcStride) _src = Int32List(rows * _srcStride);
    final cu = curr[plane];
    final cd = cdef[plane];
    for (var r = 0; r < rows; r++) {
      var y = _top + r;
      if (y > planeH - 1) y = planeH - 1;
      if (y < 0) y = 0;
      Av1Plane from;
      if (y < stripeStart) {
        if (y < stripeStart - 2) y = stripeStart - 2;
        from = cu;
      } else if (y > stripeEnd) {
        if (y > stripeEnd + 2) y = stripeEnd + 2;
        from = cu;
      } else {
        from = cd;
      }
      final srcRow = y * from.stride;
      final o = r * _srcStride;
      for (var c = 0; c < _srcStride; c++) {
        var x = c - _pad;
        if (x > planeW - 1) x = planeW - 1;
        if (x < 0) x = 0;
        _src[o + c] = from.data[srcRow + x];
      }
    }
  }

  /// Index into [_src] of plane sample (x, y).
  int _at(int x, int y) => (y - _top) * _srcStride + x + _pad;

  void _wiener(int plane, int unit, Av1Plane out, int x, int y, int w, int h) {
    final bd = p.bitDepth;
    final round0 = bd == 12 ? 5 : 3;
    final round1 = bd == 12 ? 9 : 11;
    final coeffs = p.lrWiener[plane];
    final vf = _wienerFilter(coeffs, unit * 6);
    final hf = _wienerFilter(coeffs, unit * 6 + 3);
    final offset = 1 << (bd + 7 - round0 - 1);
    final limit = (1 << (bd + 1 + 7 - round0)) - 1;
    final inter = Int32List((h + 6) * w);
    for (var r = 0; r < h + 6; r++) {
      for (var c = 0; c < w; c++) {
        final base = _at(x + c - 3, y + r - 3);
        var s = 0;
        for (var t = 0; t < 7; t++) {
          s += hf[t] * _src[base + t];
        }
        var v = _round2(s, round0);
        if (v < -offset) v = -offset;
        if (v > limit - offset) v = limit - offset;
        inter[r * w + c] = v;
      }
    }
    final maxV = (1 << bd) - 1;
    for (var r = 0; r < h; r++) {
      for (var c = 0; c < w; c++) {
        var s = 0;
        for (var t = 0; t < 7; t++) {
          s += vf[t] * inter[(r + t) * w + c];
        }
        final v = _round2(s, round1);
        out.data[(y + r) * out.stride + x + c] = v < 0
            ? 0
            : (v > maxV ? maxV : v);
      }
    }
  }

  static List<int> _wienerFilter(Int8List coeffs, int o) {
    final f = List<int>.filled(7, 0);
    f[3] = 128;
    for (var i = 0; i < 3; i++) {
      final c = coeffs[o + i];
      f[i] = c;
      f[6 - i] = c;
      f[3] -= 2 * c;
    }
    return f;
  }

  void _selfGuided(
    int plane,
    int unit,
    Av1Plane out,
    int x,
    int y,
    int w,
    int h,
  ) {
    final set = p.lrSgrSet[plane][unit];
    final params = _sgrParams[set];
    final r0 = params[0];
    final r1 = params[2];
    final flt0 = r0 != 0 ? _boxFilter(plane, x, y, w, h, set, 0) : null;
    final flt1 = r1 != 0 ? _boxFilter(plane, x, y, w, h, set, 1) : null;
    final w0 = p.lrSgrXqd[plane][unit * 2];
    final w1 = p.lrSgrXqd[plane][unit * 2 + 1];
    final w2 = (1 << 7) - w0 - w1;
    final src = cdef[plane];
    final maxV = (1 << p.bitDepth) - 1;
    for (var i = 0; i < h; i++) {
      for (var j = 0; j < w; j++) {
        final u = src.data[(y + i) * src.stride + x + j] << 4;
        var v = w1 * u;
        v += flt0 != null ? w0 * flt0[i * w + j] : w0 * u;
        v += flt1 != null ? w2 * flt1[i * w + j] : w2 * u;
        final s = _round2(v, 4 + 7);
        out.data[(y + i) * out.stride + x + j] = s < 0
            ? 0
            : (s > maxV ? maxV : s);
      }
    }
  }

  /// Box filter process (7.17.3); returns F as `h * w`.
  Int32List _boxFilter(
    int plane,
    int x,
    int y,
    int w,
    int h,
    int set,
    int pass,
  ) {
    final bd = p.bitDepth;
    final r = _sgrParams[set][pass * 2];
    final eps = _sgrParams[set][pass * 2 + 1];
    final n = (2 * r + 1) * (2 * r + 1);
    final n2e = n * n * eps;
    final s = ((1 << 20) + n2e ~/ 2) ~/ n2e;
    final oneOverN = ((1 << 12) + n ~/ 2) ~/ n;
    final aw = w + 2;
    final ah = h + 2;
    final aArr = Int32List(aw * ah);
    final bArr = Int32List(aw * ah);
    // Vertical box sums per column for the current row, columns
    // x - 1 - r .. x + w + r.
    final cols = w + 2 + 2 * r;
    final colA = Int64List(cols);
    final colB = Int64List(cols);
    for (var i = -1; i < h + 1; i++) {
      for (var cj = 0; cj < cols; cj++) {
        final xx = x - 1 - r + cj;
        var sa = 0;
        var sb = 0;
        for (var dy = -r; dy <= r; dy++) {
          final c = _src[_at(xx, y + i + dy)];
          sa += c * c;
          sb += c;
        }
        colA[cj] = sa;
        colB[cj] = sb;
      }
      for (var j = -1; j < w + 1; j++) {
        var a = 0;
        var b = 0;
        final base = j + 1;
        for (var k = 0; k <= 2 * r; k++) {
          a += colA[base + k];
          b += colB[base + k];
        }
        a = _round2(a, 2 * (bd - 8));
        final d = _round2(b, bd - 8);
        var pp = a * n - d * d;
        if (pp < 0) pp = 0;
        final z = _round2(pp * s, 20);
        final int a2;
        if (z >= 255) {
          a2 = 256;
        } else if (z == 0) {
          a2 = 1;
        } else {
          a2 = ((z << 8) + z ~/ 2) ~/ (z + 1);
        }
        final b2 = ((1 << 8) - a2) * b * oneOverN;
        final o = (i + 1) * aw + j + 1;
        aArr[o] = a2;
        bArr[o] = _round2(b2, 12);
      }
    }
    final f = Int32List(w * h);
    final src = cdef[plane];
    for (var i = 0; i < h; i++) {
      // The spec's i is relative to the 4x4 block top, which is always at an
      // even row, so its parity equals the absolute row parity.
      final odd = ((y + i) & 1) != 0;
      final shift = pass == 0 && odd ? 4 : 5;
      for (var j = 0; j < w; j++) {
        var a = 0;
        var b = 0;
        for (var dy = -1; dy <= 1; dy++) {
          final rowOdd = ((y + i + dy) & 1) != 0;
          for (var dx = -1; dx <= 1; dx++) {
            final int weight;
            if (pass == 0) {
              weight = rowOdd ? (dx == 0 ? 6 : 5) : 0;
            } else {
              weight = dx == 0 || dy == 0 ? 4 : 3;
            }
            if (weight == 0) continue;
            final o = (i + 1 + dy) * aw + j + 1 + dx;
            a += weight * aArr[o];
            b += weight * bArr[o];
          }
        }
        final v = a * src.data[(y + i) * src.stride + x + j] + b;
        f[i * w + j] = _round2(v, 8 + shift - 4);
      }
    }
    return f;
  }
}
