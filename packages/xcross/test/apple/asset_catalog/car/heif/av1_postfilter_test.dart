// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_postfilter.dart';

const _sgr = [
  [2, 12, 1, 4], [2, 15, 1, 6], [2, 18, 1, 8], [2, 21, 1, 9], //
  [2, 24, 1, 10], [2, 29, 1, 11], [2, 36, 1, 12], [2, 45, 1, 13],
  [2, 56, 1, 14], [2, 68, 1, 15], [0, 0, 1, 5], [0, 0, 1, 8],
  [0, 0, 1, 11], [0, 0, 1, 14], [2, 30, 0, 0], [2, 75, 0, 0],
];

int _r2(int x, int n) => n == 0 ? x : (x + (1 << (n - 1))) >> n;

/// A literal transcription of spec 7.17 (4x4 block walk, per-sample
/// get_source_sample) used as the reference for the optimized version.
List<Av1Plane> _specLr(
  Av1PostFilterParams p,
  List<Av1Plane> curr,
  List<Av1Plane> cdef,
) {
  final out = [
    for (final c in cdef) Av1Plane(c.width, c.height)..data.setAll(0, c.data),
  ];
  final bd = p.bitDepth;
  final maxV = (1 << bd) - 1;
  int clip1(int v) => v < 0 ? 0 : (v > maxV ? maxV : v);
  for (var y = 0; y < p.frameHeight; y += 4) {
    for (var x = 0; x < p.upscaledWidth; x += 4) {
      for (var plane = 0; plane < p.numPlanes; plane++) {
        if (p.frameRestorationType[plane] == 0) continue;
        final row = y >> 2;
        final col = x >> 2;
        final subX = plane == 0 ? 0 : p.subX;
        final subY = plane == 0 ? 0 : p.subY;
        final stripeNum = (row * 4 + 8) ~/ 64;
        final stripeStart = (-8 + stripeNum * 64) >> subY;
        final stripeEnd = stripeStart + (64 >> subY) - 1;
        final unitSize = p.loopRestorationSize[plane];
        final unitRows = Av1PostFilterParams.countUnits(
          unitSize,
          _r2(p.frameHeight, subY),
        );
        final unitCols = Av1PostFilterParams.countUnits(
          unitSize,
          _r2(p.upscaledWidth, subX),
        );
        final unitRow = math.min(
          unitRows - 1,
          ((row * 4 + 8) >> subY) ~/ unitSize,
        );
        final unitCol = math.min(unitCols - 1, ((col * 4) >> subX) ~/ unitSize);
        final planeEndX = _r2(p.upscaledWidth, subX) - 1;
        final planeEndY = _r2(p.frameHeight, subY) - 1;
        final bx = (col * 4) >> subX;
        final by = (row * 4) >> subY;
        final w = math.min(4 >> subX, planeEndX - bx + 1);
        final h = math.min(4 >> subY, planeEndY - by + 1);
        int src(int px, int py) {
          final sx = math.max(0, math.min(planeEndX, px));
          var sy = math.max(0, math.min(planeEndY, py));
          if (sy < stripeStart) {
            sy = math.max(stripeStart - 2, sy);
            return curr[plane].data[sy * curr[plane].stride + sx];
          } else if (sy > stripeEnd) {
            sy = math.min(stripeEnd + 2, sy);
            return curr[plane].data[sy * curr[plane].stride + sx];
          }
          return cdef[plane].data[sy * cdef[plane].stride + sx];
        }

        final cd = cdef[plane];
        final unit = unitRow * unitCols + unitCol;
        final type = p.lrType[plane][unit];
        if (type == 1) {
          final r0 = bd == 12 ? 5 : 3;
          final r1 = bd == 12 ? 9 : 11;
          List<int> filt(int o) {
            final f = List.filled(7, 0)..[3] = 128;
            for (var i = 0; i < 3; i++) {
              final c = p.lrWiener[plane][unit * 6 + o + i];
              f[i] = c;
              f[6 - i] = c;
              f[3] -= 2 * c;
            }
            return f;
          }

          final vf = filt(0);
          final hf = filt(3);
          final offset = 1 << (bd + 7 - r0 - 1);
          final limit = (1 << (bd + 1 + 7 - r0)) - 1;
          final inter = List.generate(h + 6, (_) => List.filled(w, 0));
          for (var r = 0; r < h + 6; r++) {
            for (var c = 0; c < w; c++) {
              var s = 0;
              for (var t = 0; t < 7; t++) {
                s += hf[t] * src(bx + c + t - 3, by + r - 3);
              }
              inter[r][c] = _r2(s, r0).clamp(-offset, limit - offset);
            }
          }
          for (var r = 0; r < h; r++) {
            for (var c = 0; c < w; c++) {
              var s = 0;
              for (var t = 0; t < 7; t++) {
                s += vf[t] * inter[r + t][c];
              }
              out[plane].data[(by + r) * cd.stride + bx + c] = clip1(
                _r2(s, r1),
              );
            }
          }
        } else if (type == 2) {
          final set = p.lrSgrSet[plane][unit];
          List<List<int>>? box(int pass) {
            final r = _sgr[set][pass * 2];
            if (r == 0) return null;
            final eps = _sgr[set][pass * 2 + 1];
            final n = (2 * r + 1) * (2 * r + 1);
            final n2e = n * n * eps;
            final s = ((1 << 20) + n2e ~/ 2) ~/ n2e;
            final a = List.generate(h + 2, (_) => List.filled(w + 2, 0));
            final b = List.generate(h + 2, (_) => List.filled(w + 2, 0));
            for (var i = -1; i < h + 1; i++) {
              for (var j = -1; j < w + 1; j++) {
                var sa = 0;
                var sb = 0;
                for (var dy = -r; dy <= r; dy++) {
                  for (var dx = -r; dx <= r; dx++) {
                    final c = src(bx + j + dx, by + i + dy);
                    sa += c * c;
                    sb += c;
                  }
                }
                sa = _r2(sa, 2 * (bd - 8));
                final d = _r2(sb, bd - 8);
                final pp = math.max(0, sa * n - d * d);
                final z = _r2(pp * s, 20);
                final a2 = z >= 255
                    ? 256
                    : z == 0
                    ? 1
                    : ((z << 8) + z ~/ 2) ~/ (z + 1);
                final oneOverN = ((1 << 12) + n ~/ 2) ~/ n;
                a[i + 1][j + 1] = a2;
                b[i + 1][j + 1] = _r2((256 - a2) * sb * oneOverN, 12);
              }
            }
            final f = List.generate(h, (_) => List.filled(w, 0));
            for (var i = 0; i < h; i++) {
              final shift = pass == 0 && (i & 1) != 0 ? 4 : 5;
              for (var j = 0; j < w; j++) {
                var sa = 0;
                var sb = 0;
                for (var dy = -1; dy <= 1; dy++) {
                  for (var dx = -1; dx <= 1; dx++) {
                    final weight = pass == 0
                        ? (((i + dy) & 1) != 0 ? (dx == 0 ? 6 : 5) : 0)
                        : (dx == 0 || dy == 0 ? 4 : 3);
                    sa += weight * a[i + 1 + dy][j + 1 + dx];
                    sb += weight * b[i + 1 + dy][j + 1 + dx];
                  }
                }
                final v = sa * cd.data[(by + i) * cd.stride + bx + j] + sb;
                f[i][j] = _r2(v, 8 + shift - 4);
              }
            }
            return f;
          }

          final f0 = box(0);
          final f1 = box(1);
          final w0 = p.lrSgrXqd[plane][unit * 2];
          final w1 = p.lrSgrXqd[plane][unit * 2 + 1];
          final w2 = 128 - w0 - w1;
          for (var i = 0; i < h; i++) {
            for (var j = 0; j < w; j++) {
              final u = cd.data[(by + i) * cd.stride + bx + j] << 4;
              var v = w1 * u;
              v += f0 != null ? w0 * f0[i][j] : w0 * u;
              v += f1 != null ? w2 * f1[i][j] : w2 * u;
              out[plane].data[(by + i) * cd.stride + bx + j] = clip1(
                _r2(v, 11),
              );
            }
          }
        }
      }
    }
  }
  return out;
}

List<Av1Plane> _planes(
  math.Random rnd,
  int width,
  int height,
  int subX,
  int subY,
  int bd, {
  bool smooth = true,
}) {
  final maxV = (1 << bd) - 1;
  return [
    for (var plane = 0; plane < 3; plane++)
      () {
        final w = plane == 0 ? width : width >> subX;
        final h = plane == 0 ? height : height >> subY;
        final pl = Av1Plane(w, h);
        for (var y = 0; y < h; y++) {
          for (var x = 0; x < w; x++) {
            // Smooth gradient plus noise so filters do something.
            final base = smooth
                ? ((x * 7 + y * 3) * maxV ~/ (w * 7 + h * 3))
                : rnd.nextInt(maxV + 1);
            pl.data[y * w + x] =
                (base + rnd.nextInt(maxV ~/ 8 + 1) - maxV ~/ 16).clamp(0, maxV);
          }
        }
        return pl;
      }(),
  ];
}

void main() {
  group('loop restoration matches the literal spec walk', () {
    for (final (bd, subX, subY, fw, fh, size) in [
      (8, 1, 1, 150, 133, 64),
      (10, 1, 1, 97, 201, 128),
      (8, 0, 0, 77, 70, 64),
      (12, 1, 0, 130, 90, 64),
      (8, 1, 1, 260, 140, 256),
    ]) {
      test('bd $bd sub $subX$subY ${fw}x$fh unit $size', () {
        final rnd = math.Random(bd * 1000 + fw);
        final miCols = 2 * ((fw + 7) >> 3);
        final miRows = 2 * ((fh + 7) >> 3);
        final curr = _planes(rnd, miCols * 4, miRows * 4, subX, subY, bd);
        final cdef = _planes(rnd, miCols * 4, miRows * 4, subX, subY, bd);
        final sizes = [
          size,
          math.max(32, size >> (subX & subY)),
          math.max(32, size >> (subX & subY)),
        ];
        final types = <Uint8List>[];
        final wiener = <Int8List>[];
        final sets = <Uint8List>[];
        final xqd = <Int16List>[];
        for (var plane = 0; plane < 3; plane++) {
          final sx = plane == 0 ? 0 : subX;
          final sy = plane == 0 ? 0 : subY;
          final n =
              Av1PostFilterParams.countUnits(sizes[plane], _r2(fh, sy)) *
              Av1PostFilterParams.countUnits(sizes[plane], _r2(fw, sx));
          types.add(Uint8List.fromList(List.generate(n, (i) => (i + 1) % 3)));
          wiener.add(
            Int8List.fromList(
              List.generate(n * 6, (i) {
                // Spec ranges: c0 -5..10 (0 for chroma), c1 -23..8,
                // c2 -17..46.
                final k = i % 3;
                if (k == 0) return plane == 0 ? rnd.nextInt(16) - 5 : 0;
                if (k == 1) return rnd.nextInt(32) - 23;
                return rnd.nextInt(64) - 17;
              }),
            ),
          );
          sets.add(
            Uint8List.fromList(List.generate(n, (_) => rnd.nextInt(16))),
          );
          xqd.add(
            Int16List.fromList(
              List.generate(
                n * 2,
                (i) => i.isEven ? rnd.nextInt(128) - 96 : rnd.nextInt(128) - 32,
              ),
            ),
          );
        }
        final p = Av1PostFilterParams(
          bitDepth: bd,
          subX: subX,
          subY: subY,
          numPlanes: 3,
          miRows: miRows,
          miCols: miCols,
          frameWidth: fw,
          frameHeight: fh,
          frameRestorationType: const [3, 1, 2],
          loopRestorationSize: sizes,
          lrType: types,
          lrWiener: wiener,
          lrSgrSet: sets,
          lrSgrXqd: xqd,
        );
        final got = Av1LoopRestoration(p, curr, cdef).apply();
        final want = _specLr(p, curr, cdef);
        for (var plane = 0; plane < 3; plane++) {
          expect(got[plane].data, want[plane].data, reason: 'plane $plane');
        }
        // Something was actually filtered.
        expect(got[0].data, isNot(cdef[0].data));
      });
    }
  });

  group('CDEF', () {
    Av1PostFilterParams params(int w, int h, {int idx = 0, int bd = 8}) {
      final miCols = 2 * ((w + 7) >> 3);
      final miRows = 2 * ((h + 7) >> 3);
      return Av1PostFilterParams(
        bitDepth: bd,
        subX: 1,
        subY: 1,
        numPlanes: 3,
        miRows: miRows,
        miCols: miCols,
        frameWidth: w,
        frameHeight: h,
        cdefEnabled: true,
        cdefYPri: const [8, 0, 0, 0, 0, 0, 0, 0],
        cdefYSec: const [2, 0, 0, 0, 0, 0, 0, 0],
        cdefUvPri: const [4, 0, 0, 0, 0, 0, 0, 0],
        cdefUvSec: const [1, 0, 0, 0, 0, 0, 0, 0],
        cdefIdx: Int8List(((miRows + 15) >> 4) * ((miCols + 15) >> 4))
          ..fillRange(0, ((miRows + 15) >> 4) * ((miCols + 15) >> 4), idx),
        skip: Uint8List(miRows * miCols),
      );
    }

    test('direction of row/column patterns', () {
      final p = params(16, 16);
      final rows = Av1Plane(16, 16);
      final cols = Av1Plane(16, 16);
      for (var y = 0; y < 16; y++) {
        for (var x = 0; x < 16; x++) {
          rows.data[y * 16 + x] = y.isEven ? 200 : 50;
          cols.data[y * 16 + x] = x.isEven ? 200 : 50;
        }
      }
      final cdef = Av1Cdef(p)..apply([rows, Av1Plane(8, 8), Av1Plane(8, 8)]);
      expect(cdef.direction(0, 0).$1, 2);
      final cdef2 = Av1Cdef(p)..apply([cols, Av1Plane(8, 8), Av1Plane(8, 8)]);
      expect(cdef2.direction(0, 0).$1, 6);
    });

    test('flat planes stay flat, off blocks are untouched', () {
      final rnd = math.Random(1);
      final flat = [
        Av1Plane(32, 32)..data.fillRange(0, 1024, 100),
        Av1Plane(16, 16)..data.fillRange(0, 256, 60),
        Av1Plane(16, 16)..data.fillRange(0, 256, 70),
      ];
      final out = av1PostFilter(flat, params(32, 32));
      expect(out[0].data.every((v) => v == 100), isTrue);
      final noisy = _planes(rnd, 32, 32, 1, 1, 8, smooth: false);
      final off = av1PostFilter(noisy, params(32, 32, idx: -1));
      expect(off[0].data, noisy[0].data);
    });

    test('filters noise towards neighbours within the local range', () {
      final rnd = math.Random(2);
      final noisy = _planes(rnd, 64, 48, 1, 1, 10);
      final out = av1PostFilter(noisy, params(64, 48, bd: 10));
      expect(out[0].data, isNot(noisy[0].data));
      for (var i = 0; i < out[0].data.length; i++) {
        expect(out[0].data[i], inInclusiveRange(0, 1023));
      }
    });
  });

  group('superres', () {
    test('constant planes stay constant at the upscaled width', () {
      final p = Av1PostFilterParams(
        bitDepth: 8,
        subX: 1,
        subY: 1,
        numPlanes: 3,
        miRows: 8,
        miCols: 14,
        frameWidth: 53,
        frameHeight: 30,
        upscaledWidth: 106,
        useSuperres: true,
        superresDenom: 16,
      );
      final planes = [
        Av1Plane(56, 32)..data.fillRange(0, 56 * 32, 77),
        Av1Plane(28, 16)..data.fillRange(0, 28 * 16, 33),
        Av1Plane(28, 16)..data.fillRange(0, 28 * 16, 99),
      ];
      final out = av1PostFilter(planes, p);
      expect(out[0].width, 106);
      expect(out[1].width, 53);
      for (var y = 0; y < 30; y++) {
        for (var x = 0; x < 106; x++) {
          expect(out[0].data[y * out[0].stride + x], 77);
        }
      }
    });

    test('a ramp upscales monotonically', () {
      final p = Av1PostFilterParams(
        bitDepth: 8,
        subX: 1,
        subY: 1,
        numPlanes: 1,
        miRows: 2,
        miCols: 16,
        frameWidth: 64,
        frameHeight: 8,
        upscaledWidth: 128,
        useSuperres: true,
        superresDenom: 16,
      );
      final pl = Av1Plane(64, 8);
      for (var i = 0; i < pl.data.length; i++) {
        pl.data[i] = (i % 64) * 4;
      }
      final out = av1PostFilter([pl], p)[0];
      for (var x = 8; x < 120; x++) {
        expect(out.data[x + 1], greaterThanOrEqualTo(out.data[x]));
      }
      // Centre positions sample about x / 2.
      expect(out.data[64], closeTo(32 * 4, 6));
    });
  });
}
