// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/raster_blend.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/raster_filter.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';

const _red = SolidPaint(VectorColor(1, 0, 0));
const _white = SolidPaint(VectorColor(1, 1, 1));

/// (b, g, r, a) at (x, y).
List<int> _px(BitmapSource b, int x, int y) {
  final o = (y * b.width + x) * 4;
  return b.bgra.sublist(o, o + 4);
}

VectorPath _rect(double x, double y, double w, double h) =>
    VectorPath()..addRect(x, y, w, h);

void main() {
  group('blend modes', () {
    BitmapSource draw(BlendMode mode, VectorColor top) =>
        (VectorCanvas(1, 1)
              ..fill(
                _rect(0, 0, 1, 1),
                const SolidPaint(VectorColor(.5, .5, 1)),
              )
              ..fill(_rect(0, 0, 1, 1), SolidPaint(top), blendMode: mode))
            .toBitmap();

    test('multiply/screen/difference', () {
      const c = VectorColor(.5, 1, 0);
      expect(_px(draw(BlendMode.multiply, c), 0, 0), [0, 128, 64, 255]);
      expect(_px(draw(BlendMode.screen, c), 0, 0), [255, 255, 191, 255]);
      expect(_px(draw(BlendMode.difference, c), 0, 0), [255, 128, 0, 255]);
    });

    test('luminosity keeps backdrop hue', () {
      final b = _px(draw(BlendMode.luminosity, VectorColor.black), 0, 0);
      expect(b, [0, 0, 0, 255]);
    });

    test('blend over transparent is normal', () {
      final b =
          (VectorCanvas(1, 1)
                ..fill(_rect(0, 0, 1, 1), _red, blendMode: BlendMode.multiply))
              .toBitmap();
      expect(_px(b, 0, 0), [0, 0, 255, 255]);
    });

    test('layer blend mode', () {
      final c = VectorCanvas(1, 1)
        ..fill(_rect(0, 0, 1, 1), _white)
        ..beginLayer(blendMode: BlendMode.multiply)
        ..fill(_rect(0, 0, 1, 1), const SolidPaint(VectorColor(0, 1, 0)))
        ..endLayer();
      expect(_px(c.toBitmap(), 0, 0), [0, 255, 0, 255]);
    });
  });

  group('masks', () {
    test('luminance mask modulates a layer', () {
      final c = VectorCanvas(10, 1);
      final mask = c.renderMask(() {
        c
          ..fill(_rect(0, 0, 5, 1), _white)
          ..fill(_rect(5, 0, 5, 1), const SolidPaint(VectorColor(.5, .5, .5)));
      });
      c
        ..beginLayer(mask: mask)
        ..fill(_rect(0, 0, 10, 1), _red)
        ..endLayer();
      final b = c.toBitmap();
      expect(_px(b, 2, 0), [0, 0, 255, 255]);
      expect(_px(b, 7, 0)[3], closeTo(128, 1));
    });

    test('alpha mask and backdrop', () {
      final c = VectorCanvas(4, 1);
      final alpha = c.renderMask(
        () => c.fill(
          _rect(0, 0, 2, 1),
          const SolidPaint(VectorColor(0, 0, 0, .5)),
        ),
        type: MaskType.alpha,
      );
      expect(alpha.coverage[0], closeTo(.5, 1e-6));
      expect(alpha.coverage[3], 0);
      final lum = c.renderMask(() {}, backdrop: const VectorColor(1, 1, 1));
      expect(lum.coverage[0], closeTo(1, 1e-6));
    });

    test('clipToMask and restore', () {
      final c = VectorCanvas(4, 1);
      final m = c.renderMask(
        () => c.fill(_rect(0, 0, 2, 1), _white),
        type: MaskType.alpha,
      );
      c
        ..save()
        ..clipToMask(m)
        ..fill(_rect(0, 0, 4, 1), _red)
        ..restore()
        ..fill(_rect(3, 0, 1, 1), _red);
      final b = c.toBitmap();
      expect(_px(b, 0, 0)[3], 255);
      expect(_px(b, 2, 0)[3], 0);
      expect(_px(b, 3, 0)[3], 255);
    });
  });

  group('filters', () {
    test('gaussian blur preserves mass and spreads', () {
      final img = RasterImage(41, 1);
      img.pixels[20 * 4 + 3] = 1;
      for (final s in [1.0, 5.0]) {
        final out = gaussianBlur(img, s, 0);
        var sum = 0.0;
        for (var i = 3; i < out.pixels.length; i += 4) {
          sum += out.pixels[i];
        }
        expect(sum, closeTo(1, 1e-3));
        expect(out.pixels[20 * 4 + 3], lessThan(0.5));
        expect(out.pixels[22 * 4 + 3], greaterThan(0));
      }
    });

    test('offset, flood, composite, color matrix', () {
      final src = RasterImage(4, 1);
      src.pixels[3] = 1;
      expect(offset(src, 2, 0).pixels[2 * 4 + 3], 1);
      final f = flood(4, 1, const VectorColor(0, 1, 0, .5));
      expect(f.pixels.sublist(0, 4), [0, .5, 0, .5]);
      final inside = composite(f, src, CompositeOperator.inside);
      expect(inside.pixels[3], .5);
      expect(inside.pixels[7], 0);
      final lum = colorMatrix(
        flood(1, 1, VectorColor.black.withAlpha(1)),
        luminanceToAlphaMatrix,
      );
      expect(lum.pixels[3], 0);
      final grey = colorMatrix(
        flood(1, 1, const VectorColor(1, 0, 0)),
        saturateMatrix(0),
      );
      expect(grey.pixels[0], closeTo(.213, 1e-3));
      expect(grey.pixels[1], closeTo(.213, 1e-3));
    });

    test('layer filter: drop shadow', () {
      final c = VectorCanvas(20, 20)
        ..beginLayer(
          filter: (s) => dropShadow(s, 4, 4, 0, 0, VectorColor.black),
        )
        ..fill(_rect(2, 2, 8, 8), _red)
        ..endLayer();
      final b = c.toBitmap();
      expect(_px(b, 5, 5), [0, 0, 255, 255]);
      expect(_px(b, 12, 12), [0, 0, 0, 255]);
      expect(_px(b, 15, 15)[3], 0);
    });
  });

  test('pattern paint tiles and follows its transform', () {
    final paint = PatternPaint(
      width: 4,
      height: 4,
      draw: (c) => c.fill(_rect(0, 0, 2, 2), _red),
      transform: const Affine.scaling(2),
    );
    final b = (VectorCanvas(
      16,
      16,
    )..fill(_rect(0, 0, 16, 16), paint)).toBitmap();
    expect(_px(b, 1, 1)[3], 255);
    expect(_px(b, 5, 1)[3], 0);
    expect(_px(b, 9, 9)[3], 255);
    expect(_px(b, 13, 9)[3], 0);
  });
}
