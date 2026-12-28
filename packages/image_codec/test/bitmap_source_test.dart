// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:image_codec/shared/bitmap_source.dart';
import 'package:test/test.dart';

/// A 4x3 RGBA image: pixel (x, y) = (60x, 80y, 100, alpha).
img.Image _rgba({int alpha = 255}) {
  final image = img.Image(width: 4, height: 3, numChannels: 4);
  for (final p in image) {
    p
      ..r = p.x * 60
      ..g = p.y * 80
      ..b = 100
      ..a = alpha;
  }
  return image;
}

List<int> _px(BitmapSource s, int x, int y) {
  final o = (y * s.width + x) * 4;
  return s.bgra.sublist(o, o + 4);
}

void main() {
  test('png rgba premultiplies with rounding and detects alpha', () {
    final s = BitmapSource.decode(img.encodePng(_rgba(alpha: 128)), 'a.png');
    expect(s.opaque, isFalse);
    // b=100 -> (100*128+127)~/255 = 50, r=180 -> 90, g=160 -> 80
    expect(_px(s, 3, 2), [50, 80, 90, 128]);
  });

  test('opaque png keeps exact BGRA', () {
    final s = BitmapSource.decode(img.encodePng(_rgba()), 'a.png');
    expect(s.opaque, isTrue);
    expect((s.width, s.height), (4, 3));
    expect(s.bgra.length, 4 * 3 * 4);
    expect(_px(s, 1, 2), [100, 160, 60, 255]);
  });

  test('palettes without alpha are opaque at every depth', () {
    for (final format in [
      img.Format.uint1,
      img.Format.uint2,
      img.Format.uint4,
      img.Format.uint8,
    ]) {
      final image = img.Image(
        width: 2,
        height: 1,
        format: format,
        palette: img.PaletteUint8(2, 3)..setRgb(1, 200, 30, 60),
      );
      image.getPixel(1, 0).index = 1;
      final s = BitmapSource.decode(img.encodePng(image), 'a.png');
      expect(s.opaque, isTrue, reason: '$format');
      expect(_px(s, 0, 0), [0, 0, 0, 255], reason: '$format');
      expect(_px(s, 1, 0), [60, 30, 200, 255], reason: '$format');
    }
  });

  test('16-bit png is scaled, not truncated', () {
    final image = img.Image(
      width: 2,
      height: 1,
      numChannels: 4,
      format: img.Format.uint16,
    );
    image.getPixel(0, 0)
      ..r = 65535
      ..g =
          32896 // 128.0 in 8 bit
      ..b = 257
      ..a = 65535;
    image.getPixel(1, 0)
      ..r = 65535
      ..a = 0;
    final s = BitmapSource.decode(img.encodePng(image), 'deep.png');
    expect(_px(s, 0, 0), [1, 128, 255, 255]);
    expect(_px(s, 1, 0), [0, 0, 0, 0]);
    expect(s.opaque, isFalse);
  });

  test('gray and gray+alpha png replicate luminance', () {
    final gray = img.Image(width: 1, height: 1, numChannels: 1)
      ..getPixel(0, 0).r = 77;
    expect(_px(BitmapSource.decode(img.encodePng(gray), 'g.png'), 0, 0), [
      77,
      77,
      77,
      255,
    ]);
    final ga = img.Image(width: 1, height: 1, numChannels: 2);
    ga.getPixel(0, 0)
      ..r = 200
      ..a = 51;
    final s = BitmapSource.decode(img.encodePng(ga), 'ga.png');
    const c = (200 * 51 + 127) ~/ 255;
    expect(_px(s, 0, 0), [c, c, c, 51]);
  });

  test('palette png with tRNS', () {
    final image = img.Image(
      width: 2,
      height: 1,
      numChannels: 4,
      withPalette: true,
    );
    image.palette!
      ..setRgba(0, 255, 0, 0, 255)
      ..setRgba(1, 0, 0, 255, 0);
    image.getPixel(0, 0).index = 0;
    image.getPixel(1, 0).index = 1;
    final s = BitmapSource.decode(img.encodePng(image), 'p.png');
    expect(_px(s, 0, 0), [0, 0, 255, 255]);
    expect(_px(s, 1, 0)[3], 0);
    expect(s.opaque, isFalse);
  });

  test('jpeg honours EXIF orientation', () {
    final image = img.Image(width: 16, height: 8);
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    image.exif.imageIfd.orientation = 6; // rotate 90 cw
    final s = BitmapSource.decode(img.encodeJpg(image), 'photo.JPG');
    expect((s.width, s.height), (8, 16));
    expect(s.opaque, isTrue);
  });

  final lossless = <String, Uint8List Function(img.Image)>{
    'a.bmp': img.encodeBmp,
    'a.tif': img.encodeTiff,
    'a.tga': img.encodeTga,
    'a.ico': img.encodeIco,
    'a.webp': img.encodeWebP,
  };
  for (final MapEntry(key: path, value: encode) in lossless.entries) {
    test('decodes $path', () {
      final s = BitmapSource.decode(encode(_rgba()), path);
      expect((s.width, s.height), (4, 3));
      expect(_px(s, 1, 2), [100, 160, 60, 255]);
    });
  }

  test('gif uses the first frame', () {
    final first = img.Image(width: 32, height: 32);
    img.fill(first, color: img.ColorRgb8(255, 0, 0));
    final second = img.Image(width: 32, height: 32);
    img.fill(second, color: img.ColorRgb8(0, 0, 255));
    first.addFrame(second);
    final bytes = img.encodeGif(first);
    final s = BitmapSource.decode(bytes, 'anim.gif');
    expect((s.width, s.height), (32, 32));
    final reference = img.decodeGif(bytes)!;
    expect(reference.numFrames, 2);
    final p = reference.getPixel(0, 0);
    expect(_px(s, 0, 0), [p.b, p.g, p.r, 255]);
    final last = reference.frames.last.getPixel(0, 0);
    expect([last.b, last.g, last.r], isNot([p.b, p.g, p.r]));
  });

  for (final ext in ['pdf', 'svg']) {
    test('$ext fails with a clear error naming the file', () {
      expect(
        () => BitmapSource.decode(Uint8List(16), 'Assets/x.$ext'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            allOf(contains('Assets/x.$ext'), contains(ext.toUpperCase())),
          ),
        ),
      );
    });
  }

  test('garbage fails naming the file', () {
    expect(
      () => BitmapSource.decode(Uint8List.fromList([1, 2, 3]), 'bad.png'),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('bad.png'),
        ),
      ),
    );
  });

  test('takes the extension from the file name only', () {
    expect(
      () => BitmapSource.decode(Uint8List(0), 'x.heic/noext'),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          isNot(contains('HEIC')),
        ),
      ),
    );
  });
}
