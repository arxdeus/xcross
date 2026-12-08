// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/font_glyph_font.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';

void main() {
  for (final ext in ['ttf', 'otf']) {
    test('$ext: mapped, positioned and scaled outlines', () {
      final font = GlyphFont.parse(
        File(
          'test/apple/asset_catalog/car/fixtures/fonts/box.$ext',
        ).readAsBytesSync(),
      );
      final gid = font.glyphForUnicode(0x10100)!;
      expect(gid, font.glyphForName('doubleBox'));
      expect(font.advanceWidth(gid), 600);
      final bitmap =
          (VectorCanvas(50, 40)
                ..concat(const Affine.scaling(100))
                ..concat(font.fontMatrix)
                ..fill(
                  font.glyphPath(gid),
                  const SolidPaint(VectorColor.black),
                ))
              .toBitmap();
      expect(bitmap.bgra[3], 255);
      expect(bitmap.bgra[25 * 4 + 3], 0);
      expect(bitmap.bgra[35 * 4 + 3], 255);
    });
  }
}
