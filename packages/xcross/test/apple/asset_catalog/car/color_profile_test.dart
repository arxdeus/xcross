// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';

const _dir = 'test/apple/asset_catalog/car/fixtures/color';

void main() {
  // `<name>_srgb.png` is the 8-bit rendition actool wrote for `<name>`,
  // extracted with CoreUI on macOS.
  for (final (src, ref) in [
    ('display_p3.png', 'display_p3_srgb.png'),
    ('display_p3.jpg', 'display_p3_jpeg_srgb.png'),
    ('adobe_rgb.png', 'adobe_rgb_srgb.png'),
    ('bt2020.png', 'bt2020_srgb.png'),
    ('gray.png', 'gray_srgb.png'),
  ]) {
    test('$src is converted to sRGB like actool', () {
      final warnings = <String>[];
      final s = BitmapSource.decode(
        File('$_dir/$src').readAsBytesSync(),
        src,
        onWarning: warnings.add,
      );
      expect(warnings, isEmpty);
      final r = BitmapSource.fromImage(
        img.decodePng(File('$_dir/$ref').readAsBytesSync())!,
      );
      expect((s.width, s.height), (r.width, r.height));
      var maxDiff = 0;
      var sum = 0;
      for (var i = 0; i < s.bgra.length; i++) {
        final d = (s.bgra[i] - r.bgra[i]).abs();
        if (d > maxDiff) maxDiff = d;
        sum += d;
      }
      final mean = sum / s.bgra.length;
      printOnFailure('max $maxDiff mean $mean');
      expect(maxDiff, lessThanOrEqualTo(3));
      expect(mean, lessThan(0.6));
    });
  }

  test('a Display P3 HEIC (colr prof) is converted to sRGB', () {
    // Reference: ImageIO matched to sRGB (`sips -m sRGB`). Colors outside
    // sRGB are mapped differently by ColorSync, so only most pixels agree.
    final s = BitmapSource.decode(
      File('$_dir/display_p3.heic').readAsBytesSync(),
      'p3.heic',
    );
    final r = BitmapSource.fromImage(
      img.decodePng(File('$_dir/display_p3_heic_srgb.png').readAsBytesSync())!,
    );
    expect((s.width, s.height), (r.width, r.height));
    var close = 0;
    for (var i = 0; i < s.bgra.length; i++) {
      if ((s.bgra[i] - r.bgra[i]).abs() <= 2) close++;
    }
    expect(close / s.bgra.length, greaterThan(0.95));
  });

  test('untagged images are unchanged', () {
    final image = img.Image(width: 2, height: 1)
      ..setPixelRgb(0, 0, 10, 200, 30)
      ..setPixelRgb(1, 0, 255, 0, 128);
    final s = BitmapSource.decode(img.encodePng(image), 'a.png');
    expect(s.bgra, [30, 200, 10, 255, 128, 0, 255, 255]);
  });
}
