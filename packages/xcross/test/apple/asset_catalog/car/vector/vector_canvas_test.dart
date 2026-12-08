// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';

const _red = SolidPaint(VectorColor(1, 0, 0));
const _blue = SolidPaint(VectorColor(0, 0, 1));

/// (b, g, r, a) at (x, y).
List<int> _px(BitmapSource b, int x, int y) {
  final o = (y * b.width + x) * 4;
  return b.bgra.sublist(o, o + 4);
}

int _alpha(BitmapSource b, int x, int y) => _px(b, x, y)[3];

VectorPath _star() {
  final p = VectorPath();
  for (var i = 0; i < 5; i++) {
    final a = -math.pi / 2 + i * 4 * math.pi / 5;
    final x = 50 + 45 * math.cos(a);
    final y = 50 + 45 * math.sin(a);
    if (i == 0) {
      p.moveTo(x, y);
    } else {
      p.lineTo(x, y);
    }
  }
  return p..close();
}

void main() {
  test('half-pixel aligned rect has exact edge coverage', () {
    final c = VectorCanvas(10, 10)
      ..fill(VectorPath()..addRect(2.5, 2, 5, 4), _red);
    final b = c.toBitmap();
    expect(_px(b, 4, 3), [0, 0, 255, 255]);
    expect(_alpha(b, 2, 3), closeTo(128, 1));
    expect(_alpha(b, 7, 3), closeTo(128, 1));
    expect(_alpha(b, 1, 3), 0);
    expect(_alpha(b, 4, 6), 0);
    expect(b.opaque, isFalse);
  });

  test('evenOdd leaves the star center empty, nonZero fills it', () {
    final nz = (VectorCanvas(100, 100)..fill(_star(), _red)).toBitmap();
    final eo = (VectorCanvas(
      100,
      100,
    )..fill(_star(), _red, rule: FillRule.evenOdd)).toBitmap();
    expect(_alpha(nz, 50, 52), 255);
    expect(_alpha(eo, 50, 52), 0);
    expect(_alpha(eo, 50, 10), 255);
  });

  test('stroke caps', () {
    VectorPath line() => VectorPath()
      ..moveTo(5, 10)
      ..lineTo(15, 10);
    BitmapSource draw(StrokeCap cap) => (VectorCanvas(
      20,
      20,
    )..stroke(line(), StrokeStyle(width: 4, cap: cap), _red)).toBitmap();
    expect(_alpha(draw(StrokeCap.butt), 10, 9), 255);
    expect(_alpha(draw(StrokeCap.butt), 3, 9), 0);
    expect(_alpha(draw(StrokeCap.square), 3, 9), 255);
    expect(_alpha(draw(StrokeCap.round), 3, 9), greaterThan(100));
    expect(_alpha(draw(StrokeCap.round), 3, 8), lessThan(255));
  });

  test('stroke joins', () {
    VectorPath corner() => VectorPath()
      ..moveTo(5, 30)
      ..lineTo(20, 10)
      ..lineTo(35, 30);
    BitmapSource draw(StrokeJoin join, [double limit = 10]) =>
        (VectorCanvas(40, 40)..stroke(
              corner(),
              StrokeStyle(width: 4, join: join, miterLimit: limit),
              _red,
            ))
            .toBitmap();
    // Miter tip lies above the vertex at (20, 10).
    // Miter tip at y = 6.67, bevel edge at y = 8.8, round top at y = 8.
    expect(_alpha(draw(StrokeJoin.miter), 20, 8), 255);
    expect(_alpha(draw(StrokeJoin.miter), 20, 7), greaterThan(80));
    expect(_alpha(draw(StrokeJoin.bevel), 20, 8), lessThan(80));
    expect(_alpha(draw(StrokeJoin.bevel), 20, 7), 0);
    expect(_alpha(draw(StrokeJoin.miter, 1), 20, 7), 0);
    expect(_alpha(draw(StrokeJoin.round), 20, 8), greaterThan(150));
    expect(_alpha(draw(StrokeJoin.round), 20, 7), 0);
  });

  test('dashes and zero-length dots', () {
    final dashed =
        (VectorCanvas(40, 10)..stroke(
              VectorPath()
                ..moveTo(0, 5)
                ..lineTo(40, 5),
              const StrokeStyle(width: 2, dashArray: [5]),
              _red,
            ))
            .toBitmap();
    expect(_alpha(dashed, 2, 5), 255);
    expect(_alpha(dashed, 7, 5), 0);
    expect(_alpha(dashed, 12, 5), 255);
    final dot =
        (VectorCanvas(10, 10)..stroke(
              VectorPath()
                ..moveTo(5, 5)
                ..lineTo(5, 5),
              const StrokeStyle(width: 4, cap: StrokeCap.round),
              _red,
            ))
            .toBitmap();
    expect(_alpha(dot, 5, 5), 255);
  });

  test('closed stroke has a closing join', () {
    final b =
        (VectorCanvas(20, 20)..stroke(
              VectorPath()..addRect(5, 5, 10, 10),
              const StrokeStyle(width: 2),
              _red,
            ))
            .toBitmap();
    expect(_alpha(b, 4, 4), 255);
    expect(_alpha(b, 10, 10), 0);
  });

  test('linear gradient endpoints and spread', () {
    final c = VectorCanvas(100, 1)
      ..fill(
        VectorPath()..addRect(0, 0, 100, 1),
        const LinearGradientPaint(
          x1: 0,
          y1: 0,
          x2: 100,
          y2: 0,
          stops: [
            GradientStop(0, VectorColor(1, 0, 0)),
            GradientStop(1, VectorColor(0, 0, 1)),
          ],
        ),
      );
    final b = c.toBitmap();
    expect(_px(b, 0, 0)[2], greaterThan(250));
    expect(_px(b, 99, 0)[0], greaterThan(250));
    expect(_px(b, 50, 0)[2], closeTo(126, 3));
    final r =
        (VectorCanvas(100, 1)..fill(
              VectorPath()..addRect(0, 0, 100, 1),
              const LinearGradientPaint(
                x1: 0,
                y1: 0,
                x2: 50,
                y2: 0,
                spread: GradientSpread.reflect,
                stops: [
                  GradientStop(0, VectorColor(1, 0, 0)),
                  GradientStop(1, VectorColor(0, 0, 1)),
                ],
              ),
            ))
            .toBitmap();
    expect(_px(r, 99, 0)[2], greaterThan(245));
  });

  test('radial gradient center and edge', () {
    final b =
        (VectorCanvas(21, 21)..fill(
              VectorPath()..addRect(0, 0, 21, 21),
              const RadialGradientPaint(
                cx: 10.5,
                cy: 10.5,
                r: 10,
                stops: [
                  GradientStop(0, VectorColor(1, 1, 1)),
                  GradientStop(1, VectorColor.black),
                ],
              ),
            ))
            .toBitmap();
    expect(_px(b, 10, 10)[0], greaterThan(240));
    expect(_px(b, 0, 0)[0], 0);
    expect(_px(b, 15, 10)[0], closeTo(128, 15));
  });

  test('clip with save/restore', () {
    final c = VectorCanvas(20, 20)
      ..save()
      ..clip(VectorPath()..addRect(0, 0, 10, 20))
      ..fill(VectorPath()..addRect(0, 0, 20, 20), _red)
      ..restore()
      ..fill(VectorPath()..addRect(0, 15, 20, 5), _blue);
    final b = c.toBitmap();
    expect(_px(b, 5, 5), [0, 0, 255, 255]);
    expect(_alpha(b, 15, 5), 0);
    expect(_px(b, 15, 17), [255, 0, 0, 255]);
  });

  test('layer opacity composites the group once', () {
    final c = VectorCanvas(10, 10)
      ..beginLayer(opacity: 0.5)
      ..fill(VectorPath()..addRect(0, 0, 10, 10), _red)
      ..fill(VectorPath()..addRect(0, 0, 10, 10), _red)
      ..endLayer();
    expect(_px(c.toBitmap(), 5, 5), [0, 0, 128, 128]);
  });

  test('transforms', () {
    final c = VectorCanvas(20, 20)
      ..concat(const Affine.translation(10, 10))
      ..concat(Affine.rotation(math.pi / 4))
      ..fill(VectorPath()..addRect(-2, -2, 4, 4), _red);
    final b = c.toBitmap();
    expect(_alpha(b, 10, 10), 255);
    // The rotated square reaches ~2.83 px along the axes.
    expect(_alpha(b, 12, 10), greaterThan(50));
    expect(_alpha(b, 12, 12), 0);
  });

  test('ellipse area and arc', () {
    final b = (VectorCanvas(
      40,
      40,
    )..fill(VectorPath()..addEllipse(20, 20, 15, 10), _red)).toBitmap();
    var sum = 0;
    for (var i = 3; i < b.bgra.length; i += 4) {
      sum += b.bgra[i];
    }
    expect(sum / 255, closeTo(math.pi * 150, math.pi * 150 * 0.001));
    final arc = VectorPath()
      ..moveTo(5, 20)
      ..arcTo(15, 15, 0, 35, 20, largeArc: false, sweep: true)
      ..close();
    final a = (VectorCanvas(40, 40)..fill(arc, _red)).toBitmap();
    expect(_alpha(a, 20, 8), 255);
    expect(_alpha(a, 20, 25), 0);
  });

  test('drawImage samples with bilinear filtering', () {
    final rgba = Uint8List.fromList([
      ...[255, 0, 0, 255],
      ...[0, 0, 255, 255],
    ]);
    final b = (VectorCanvas(
      20,
      10,
    )..drawImage(2, 1, rgba, const Affine.scaling(10))).toBitmap();
    expect(_px(b, 2, 5), [0, 0, 255, 255]);
    expect(_px(b, 17, 5), [255, 0, 0, 255]);
    expect(b.opaque, isTrue);
  });

  test('performance: 3072x3072 with hundreds of paths', () {
    final sw = Stopwatch()..start();
    final c = VectorCanvas(3072, 3072)..concat(const Affine.scaling(3));
    final rnd = math.Random(1);
    for (var i = 0; i < 300; i++) {
      final p = VectorPath()
        ..addEllipse(
          rnd.nextDouble() * 1024,
          rnd.nextDouble() * 1024,
          10 + rnd.nextDouble() * 100,
          10 + rnd.nextDouble() * 100,
        );
      c.fill(p, _red, opacity: 0.5);
    }
    c.toBitmap();
    // ignore: avoid_print
    print('perf: ${sw.elapsedMilliseconds} ms');
  });
}
