// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart' as archive;
import 'package:image/image.dart' as img;

/// Reproducible source icons. The hashes of what `actool` makes of them are
/// recorded in the tests, so changing a sample means recording again.
abstract final class IconSamples {
  /// Icon slots: idiom, points, scale.
  static const slots = [
    ('iphone', '29x29', 1), ('iphone', '20x20', 3), ('iphone', '29x29', 3), //
    ('iphone', '60x60', 2), ('ipad', '76x76', 1), ('ipad', '76x76', 2),
    ('ipad', '83.5x83.5', 2),
  ];

  static const kinds = {
    'opaque': _opaque,
    'translucent': _translucent,
    'noise': _noise,
    'gray': _gray,
    'grayAlpha': _grayAlpha,
    'palette': _palette,
    'bilevel': _bilevel,
    'metadata': _metadata,
  };

  static int _wave(int x, int y, int size) =>
      ((x * x + y * y * 3) * 255) ~/ (4 * size * size);

  static bool _inDisc(int x, int y, int size) {
    final dx = 2 * x - size;
    final dy = 2 * y - size;
    return dx * dx + dy * dy < size * size ~/ 2;
  }

  static Uint8List _draw(
    int size,
    int channels,
    List<int> Function(int x, int y) color,
  ) {
    final image = img.Image(width: size, height: size, numChannels: channels);
    for (final p in image) {
      final c = color(p.x, p.y);
      for (var i = 0; i < channels; i++) {
        p[i] = c[i];
      }
    }
    return img.encodePng(image);
  }

  static Uint8List _opaque(int size) => _draw(
    size,
    3,
    (x, y) => _inDisc(x, y, size)
        ? [250, 250, 240]
        : [x * 255 ~/ size, 90, _wave(x, y, size)],
  );

  static Uint8List _translucent(int size) => _draw(
    size,
    4,
    (x, y) => [
      x * 255 ~/ size,
      _wave(x, y, size),
      200,
      if (_inDisc(x, y, size)) 255 else y * 200 ~/ size,
    ],
  );

  static Uint8List _noise(int size) {
    final random = SampleRandom(size);
    return _draw(
      size,
      4,
      (_, _) => [for (var i = 0; i < 4; i++) random.byte()],
    );
  }

  static Uint8List _gray(int size) =>
      _draw(size, 1, (x, y) => [_wave(x, y, size)]);

  static Uint8List _grayAlpha(int size) =>
      _draw(size, 2, (x, y) => [_wave(x, y, size), 255 - x * 255 ~/ size]);

  static Uint8List _palette(int size) {
    final palette = img.PaletteUint8(256, 4);
    for (var i = 0; i < 256; i++) {
      palette.setRgba(i, i * 37 % 256, i * 91 % 256, i, math.min(255, i * 4));
    }
    return _indexed(size, img.Format.uint8, palette, _wave);
  }

  static Uint8List _bilevel(int size) => _indexed(
    size,
    img.Format.uint1,
    img.PaletteUint8(2, 3)
      ..setRgb(0, 200, 30, 60)
      ..setRgb(1, 250, 250, 240),
    (x, y, size) => _inDisc(x, y, size) ? 1 : 0,
  );

  static Uint8List _indexed(
    int size,
    img.Format format,
    img.Palette palette,
    int Function(int x, int y, int size) index,
  ) {
    final image = img.Image(
      width: size,
      height: size,
      format: format,
      numChannels: palette.numChannels,
      palette: palette,
    );
    for (final p in image) {
      p.index = index(p.x, p.y, size);
    }
    return img.encodePng(image);
  }

  /// The opaque sample with every chunk image editors tend to leave behind.
  static Uint8List _metadata(int size) {
    final png = _opaque(size);
    final out = BytesBuilder()..add(png.sublist(0, 33));
    void chunk(String tag, List<int> data) {
      final body = [...ascii.encode(tag), ...data];
      out
        ..add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List())
        ..add(body)
        ..add(
          (ByteData(
            4,
          )..setUint32(0, archive.getCrc32(body))).buffer.asUint8List(),
        );
    }

    chunk('tEXt', ascii.encode('Software\x00xcross'));
    chunk('pHYs', [0, 0, 11, 19, 0, 0, 11, 19, 1]);
    chunk('sRGB', [1]);
    chunk('sBIT', [8, 8, 8]);
    chunk('zTXt', [
      ...ascii.encode('Comment\x00\x00'),
      ...const archive.ZLibEncoder().encode(ascii.encode('icon ' * 90)),
    ]);
    chunk('iTXt', ascii.encode('XML:com.adobe.xmp\x00\x00\x00\x00\x00<x/>'));
    chunk('caBX', [1, 2, 3]);
    out.add(png.sublist(33));
    return out.takeBytes();
  }

  /// Bytes that reach every kind of deflate block, over one window long.
  static Uint8List deflateInput(int length) {
    final random = SampleRandom(length);
    final out = Uint8List(length);
    for (var i = 0; i < length;) {
      final run = math.min(length - i, 3 + random.byte() * 2);
      final distance = 1 + random.byte() * (1 + random.byte());
      // Long noisy stretches alternate with copies.
      final noisy = i < 300 || (i >> 15).isOdd;
      for (final end = i + run; i < end; i++) {
        out[i] = noisy || distance > i ? random.byte() : out[i - distance];
      }
    }
    return out;
  }
}

/// A generator that stays the same across Dart releases.
final class SampleRandom {
  SampleRandom(this._state);

  int _state;

  int byte() {
    _state = (_state * 1103515245 + 12345) & 0x7fffffff;
    return (_state >> 16) & 0xff;
  }
}
