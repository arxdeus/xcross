// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/hevc_picture.dart';

const _betaTable = [
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 7, 8, 9, 10, 11, 12, //
  13, 14, 15, 16, 17, 18, 20, 22, 24, 26, 28, 30, 32, 34, 36, 38, 40, 42,
  44, 46, 48, 50, 52, 54, 56, 58, 60, 62, 64,
];

const _tcTable = [
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, //
  1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 5, 5, 6, 6, 7, 8, 9, 10, 11,
  13, 14, 16, 18, 20, 22, 24,
];

int _clip(int v, int lo, int hi) => v < lo ? lo : (v > hi ? hi : v);

/// Deblocking (8.7.2) and SAO (8.7.3) for an intra picture (all bS = 2).
@internal
final class HevcLoopFilter {
  HevcLoopFilter(this.d);

  final HevcPictureDecoder d;

  void run() {
    _deblock(vertical: true);
    _deblock(vertical: false);
    if (d.sps.saoEnabled) _sao();
  }

  HevcSliceHeader _header(int x, int y) =>
      d.ctbHeader[(y >> d.ctbLog2) * d.wCtb + (x >> d.ctbLog2)]!;

  void _deblock({required bool vertical}) {
    final edges = vertical ? d.edgeV : d.edgeH;
    final w4 = d.w4;
    final h4 = d.h4;
    final luma = d.planes[0];
    final st = d.width;
    final maxY = (1 << d.sps.bitDepthY) - 1;
    final bdScaleY = 1 << (d.sps.bitDepthY - 8);
    for (var by = 0; by < h4; by++) {
      for (var bx = 0; bx < w4; bx++) {
        if (edges[by * w4 + bx] == 0) continue;
        final x = bx << 2;
        final y = by << 2;
        final xp = vertical ? x - 1 : x;
        final yp = vertical ? y : y - 1;
        final pIdx = (yp >> 2) * w4 + (xp >> 2);
        final qIdx = by * w4 + bx;
        final h = _header(x, y);
        final qpL = (d.qpMap[pIdx] + d.qpMap[qIdx] + 1) >> 1;
        final beta =
            _betaTable[_clip(qpL + (h.betaOffsetDiv2 << 1), 0, 51)] * bdScaleY;
        final tc =
            _tcTable[_clip(qpL + 2 + (h.tcOffsetDiv2 << 1), 0, 53)] * bdScaleY;
        _lumaEdge(
          luma,
          y * st + x,
          vertical ? 1 : st,
          vertical ? st : 1,
          beta,
          tc,
          maxY,
          noP: d.noFilter[pIdx] != 0,
          noQ: d.noFilter[qIdx] != 0,
        );
      }
    }
    if (d.cat == 0) return;
    final sw = d.sw;
    final sh = d.sh;
    final cst = d.strides[1];
    final cw = cst;
    final ch = d.planeHeights[1];
    final maxC = (1 << d.sps.bitDepthC) - 1;
    final bdScaleC = 1 << (d.sps.bitDepthC - 8);
    for (var c = 1; c < 3; c++) {
      final plane = d.planes[c];
      final picOffset = c == 1 ? d.pps.cbQpOffset : d.pps.crQpOffset;
      if (vertical) {
        for (var xc = 8; xc < cw; xc += 8) {
          final x = xc * sw;
          for (var yc = 0; yc < ch; yc++) {
            final y = yc * sh;
            final qIdx = (y >> 2) * w4 + (x >> 2);
            if (edges[qIdx] == 0) continue;
            final pIdx = qIdx - 1;
            final tc = _chromaTc(x, y, pIdx, qIdx, picOffset, bdScaleC);
            _chromaSample(
              plane,
              yc * cst + xc,
              1,
              tc,
              maxC, //
              noP: d.noFilter[pIdx] != 0,
              noQ: d.noFilter[qIdx] != 0,
            );
          }
        }
      } else {
        for (var yc = 8; yc < ch; yc += 8) {
          final y = yc * sh;
          for (var xc = 0; xc < cw; xc++) {
            final x = xc * sw;
            final qIdx = (y >> 2) * w4 + (x >> 2);
            if (edges[qIdx] == 0) continue;
            final pIdx = qIdx - w4;
            final tc = _chromaTc(x, y, pIdx, qIdx, picOffset, bdScaleC);
            _chromaSample(
              plane,
              yc * cst + xc,
              cst,
              tc,
              maxC, //
              noP: d.noFilter[pIdx] != 0,
              noQ: d.noFilter[qIdx] != 0,
            );
          }
        }
      }
    }
  }

  int _chromaTc(int x, int y, int pIdx, int qIdx, int offset, int scale) {
    final h = _header(x, y);
    final qPi = ((d.qpMap[pIdx] + d.qpMap[qIdx] + 1) >> 1) + offset;
    final qpC = hevcChromaQp(qPi, d.cat);
    return _tcTable[_clip(qpC + 2 + (h.tcOffsetDiv2 << 1), 0, 53)] * scale;
  }

  static void _chromaSample(
    Uint16List s,
    int q0,
    int step,
    int tc,
    int maxV, {
    required bool noP,
    required bool noQ,
  }) {
    if (tc == 0) return;
    final p0 = s[q0 - step];
    final p1 = s[q0 - 2 * step];
    final q0v = s[q0];
    final q1 = s[q0 + step];
    final delta = _clip((((q0v - p0) << 2) + p1 - q1 + 4) >> 3, -tc, tc);
    if (!noP) s[q0 - step] = _clip(p0 + delta, 0, maxV);
    if (!noQ) s[q0] = _clip(q0v - delta, 0, maxV);
  }

  /// Filters one 4-line luma edge segment; [q0] is the index of q0 on
  /// line 0, [step] crosses the edge and [line] moves along it.
  static void _lumaEdge(
    Uint16List s,
    int q0,
    int step,
    int line,
    int beta,
    int tc,
    int maxV, {
    required bool noP,
    required bool noQ,
  }) {
    int px(int k, int i) => s[q0 + k * line - (i + 1) * step];
    int qx(int k, int i) => s[q0 + k * line + i * step];
    final dp0 = (px(0, 2) - 2 * px(0, 1) + px(0, 0)).abs();
    final dp3 = (px(3, 2) - 2 * px(3, 1) + px(3, 0)).abs();
    final dq0 = (qx(0, 2) - 2 * qx(0, 1) + qx(0, 0)).abs();
    final dq3 = (qx(3, 2) - 2 * qx(3, 1) + qx(3, 0)).abs();
    final dpq0 = dp0 + dq0;
    final dpq3 = dp3 + dq3;
    if (dpq0 + dpq3 >= beta) return;
    bool strongLine(int k, int dpq) =>
        2 * dpq < (beta >> 2) &&
        (px(k, 3) - px(k, 0)).abs() + (qx(k, 0) - qx(k, 3)).abs() <
            (beta >> 3) &&
        (px(k, 0) - qx(k, 0)).abs() < ((5 * tc + 1) >> 1);
    final strong = strongLine(0, dpq0) && strongLine(3, dpq3);
    final side = (beta + (beta >> 1)) >> 3;
    final dEp = dp0 + dp3 < side;
    final dEq = dq0 + dq3 < side;
    for (var k = 0; k < 4; k++) {
      final b = q0 + k * line;
      final p0 = s[b - step];
      final p1 = s[b - 2 * step];
      final p2 = s[b - 3 * step];
      final q0v = s[b];
      final q1 = s[b + step];
      final q2 = s[b + 2 * step];
      if (strong) {
        final p3 = s[b - 4 * step];
        final q3 = s[b + 3 * step];
        final t2 = 2 * tc;
        if (!noP) {
          s[b - step] = _clip(
            (p2 + 2 * p1 + 2 * p0 + 2 * q0v + q1 + 4) >> 3,
            p0 - t2,
            p0 + t2,
          );
          s[b - 2 * step] = _clip(
            (p2 + p1 + p0 + q0v + 2) >> 2,
            p1 - t2,
            p1 + t2,
          );
          s[b - 3 * step] = _clip(
            (2 * p3 + 3 * p2 + p1 + p0 + q0v + 4) >> 3,
            p2 - t2,
            p2 + t2,
          );
        }
        if (!noQ) {
          s[b] = _clip(
            (p1 + 2 * p0 + 2 * q0v + 2 * q1 + q2 + 4) >> 3,
            q0v - t2,
            q0v + t2,
          );
          s[b + step] = _clip((p0 + q0v + q1 + q2 + 2) >> 2, q1 - t2, q1 + t2);
          s[b + 2 * step] = _clip(
            (p0 + q0v + q1 + 3 * q2 + 2 * q3 + 4) >> 3,
            q2 - t2,
            q2 + t2,
          );
        }
      } else {
        var delta = (9 * (q0v - p0) - 3 * (q1 - p1) + 8) >> 4;
        if (delta.abs() >= tc * 10) continue;
        delta = _clip(delta, -tc, tc);
        if (!noP) {
          s[b - step] = _clip(p0 + delta, 0, maxV);
          if (dEp) {
            final dP = _clip(
              (((p2 + p0 + 1) >> 1) - p1 + delta) >> 1,
              -(tc >> 1),
              tc >> 1,
            );
            s[b - 2 * step] = _clip(p1 + dP, 0, maxV);
          }
        }
        if (!noQ) {
          s[b] = _clip(q0v - delta, 0, maxV);
          if (dEq) {
            final dQ = _clip(
              (((q2 + q0v + 1) >> 1) - q1 - delta) >> 1,
              -(tc >> 1),
              tc >> 1,
            );
            s[b + step] = _clip(q1 + dQ, 0, maxV);
          }
        }
      }
    }
  }

  // ------------------------------------------------------------------ SAO

  void _sao() {
    final comps = d.cat == 0 ? 1 : 3;
    for (var c = 0; c < comps; c++) {
      final plane = d.planes[c];
      final src = Uint16List.fromList(plane);
      final sx = c == 0 ? 1 : d.sw;
      final sy = c == 0 ? 1 : d.sh;
      final ctbW = d.sps.ctbSize ~/ sx;
      final ctbH = d.sps.ctbSize ~/ sy;
      final bd = c == 0 ? d.sps.bitDepthY : d.sps.bitDepthC;
      for (var ry = 0; ry < d.hCtb; ry++) {
        for (var rx = 0; rx < d.wCtb; rx++) {
          final ctb = ry * d.wCtb + rx;
          final o = ctb * 18 + c * 6;
          final type = d.sao[o];
          if (type == 0) continue;
          _saoCtb(
            plane,
            src,
            c,
            ctb,
            rx * ctbW,
            ry * ctbH,
            ctbW,
            ctbH,
            sx,
            sy,
            bd,
            o,
          );
        }
      }
    }
  }

  void _saoCtb(
    Uint16List dst,
    Uint16List src,
    int c,
    int ctb,
    int x0,
    int y0,
    int cw,
    int chh,
    int sx,
    int sy,
    int bd,
    int o,
  ) {
    final st = d.strides[c];
    final pw = st;
    final ph = d.planeHeights[c];
    final x1 = x0 + cw > pw ? pw : x0 + cw;
    final y1 = y0 + chh > ph ? ph : y0 + chh;
    final maxV = (1 << bd) - 1;
    final sao = d.sao;
    final offs = [0, sao[o + 2], sao[o + 3], sao[o + 4], sao[o + 5]];
    final w4 = d.w4;
    final checkNoFilter =
        d.sps.pcmLoopFilterDisabled || d.pps.transquantBypassEnabled;
    if (sao[o] == 1) {
      final table = Int32List(32);
      for (var k = 0; k < 4; k++) {
        table[(k + sao[o + 1]) & 31] = k + 1;
      }
      final shift = bd - 5;
      for (var y = y0; y < y1; y++) {
        for (var x = x0; x < x1; x++) {
          if (checkNoFilter &&
              d.noFilter[((y * sy) >> 2) * w4 + ((x * sx) >> 2)] != 0) {
            continue;
          }
          final v = src[y * st + x];
          final b = table[v >> shift];
          if (b != 0) dst[y * st + x] = _clip(v + offs[b], 0, maxV);
        }
      }
      return;
    }
    const hx = [-1, 0, -1, 1];
    const hy = [0, -1, -1, -1];
    final cls = sao[o + 1];
    final ax = hx[cls];
    final ay = hy[cls];
    final h = d.ctbHeader[ctb]!;
    final ctbTs = d.ctbRsToTs[ctb];
    final ctbLog2 = d.ctbLog2;
    bool nbOk(int nx, int ny) {
      if (nx < 0 || ny < 0 || nx >= pw || ny >= ph) return false;
      final lx = nx * sx;
      final ly = ny * sy;
      final nctb = (ly >> ctbLog2) * d.wCtb + (lx >> ctbLog2);
      if (nctb == ctb) return true;
      if (d.ctbSliceAddr[nctb] != d.ctbSliceAddr[ctb]) {
        final nTs = d.ctbRsToTs[nctb];
        if (nTs < ctbTs && !h.loopFilterAcrossSlices) return false;
        if (nTs > ctbTs && !d.ctbHeader[nctb]!.loopFilterAcrossSlices) {
          return false;
        }
      }
      if (!d.pps.loopFilterAcrossTiles &&
          d.tileIdTs[d.ctbRsToTs[nctb]] != d.tileIdTs[ctbTs]) {
        return false;
      }
      return true;
    }

    for (var y = y0; y < y1; y++) {
      final borderY = y == y0 || y == y1 - 1;
      for (var x = x0; x < x1; x++) {
        if (checkNoFilter &&
            d.noFilter[((y * sy) >> 2) * w4 + ((x * sx) >> 2)] != 0) {
          continue;
        }
        final ax0 = x + ax;
        final ay0 = y + ay;
        final bx0 = x - ax;
        final by0 = y - ay;
        if (borderY || x == x0 || x == x1 - 1) {
          if (!nbOk(ax0, ay0) || !nbOk(bx0, by0)) continue;
        }
        final v = src[y * st + x];
        final a = src[ay0 * st + ax0];
        final b = src[by0 * st + bx0];
        var e =
            2 + (v > a ? 1 : (v < a ? -1 : 0)) + (v > b ? 1 : (v < b ? -1 : 0));
        if (e <= 2) e = e == 2 ? 0 : e + 1;
        if (e != 0) dst[y * st + x] = _clip(v + offs[e], 0, maxV);
      }
    }
  }
}
