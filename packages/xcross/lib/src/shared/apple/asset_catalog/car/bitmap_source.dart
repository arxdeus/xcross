// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';

/// A decoded image as tightly packed, premultiplied 8-bit BGRA.
@internal
final class BitmapSource {
  const BitmapSource({
    required this.width,
    required this.height,
    required this.opaque,
    required this.bgra,
  });

  final int width;
  final int height;

  /// Whether every pixel has full alpha.
  final bool opaque;

  /// `width * height * 4` bytes, row-major, premultiplied.
  final Uint8List bgra;

  /// File extensions package:image cannot decode but people put in catalogs.
  static const _unsupported = {
    'heic': 'HEIC',
    'heif': 'HEIF',
    'avif': 'AVIF',
    'pdf': 'PDF',
    'svg': 'SVG',
  };

  /// Decodes [bytes] (PNG, JPEG, GIF, BMP, TIFF, WebP, TGA, ICO, ...) of the
  /// file [path]. Throws a [FormatException] naming [path] when it can't.
  static BitmapSource decode(Uint8List bytes, String path) {
    final fileName = path.split(RegExp(r'[/\\]')).last;
    final dot = fileName.lastIndexOf('.');
    final ext = dot < 0 ? '' : fileName.substring(dot + 1).toLowerCase();
    final unsupported = _unsupported[ext];
    if (unsupported != null) {
      throw FormatException(
        '$path: $unsupported images are not supported by the native '
        'asset catalog compiler, convert it to PNG',
      );
    }
    img.Image? decoded;
    try {
      decoded = img.decodeImage(bytes) ?? img.decodeNamedImage(path, bytes);
    } on Object catch (error) {
      throw FormatException('$path: cannot decode image: $error');
    }
    if (decoded == null) {
      throw FormatException('$path: unrecognized or unsupported image format');
    }
    // Animated images contribute their first frame only.
    var image = decoded.frames.isEmpty ? decoded : decoded.frames.first;
    final orientation = image.exif.imageIfd.hasOrientation
        ? image.exif.imageIfd.orientation!
        : 1;
    if (orientation != 1) image = img.bakeOrientation(image);
    return fromImage(image);
  }

  /// Converts [image] (any format/channel count/palette) to premultiplied
  /// BGRA, scaling high bit-depth channels rather than truncating them.
  // ignore: prefer_constructors_over_static_methods
  static BitmapSource fromImage(img.Image image) {
    final width = image.width;
    final height = image.height;
    final out = Uint8List(width * height * 4);
    final gray = image.palette == null && image.numChannels <= 2;
    var opaque = true;
    var o = 0;
    for (final p in image) {
      final r = _to8(p.rNormalized);
      final g = gray ? r : _to8(p.gNormalized);
      final b = gray ? r : _to8(p.bNormalized);
      final a = _to8(p.aNormalized);
      if (a == 255) {
        out[o] = b;
        out[o + 1] = g;
        out[o + 2] = r;
      } else {
        opaque = false;
        out[o] = (b * a + 127) ~/ 255;
        out[o + 1] = (g * a + 127) ~/ 255;
        out[o + 2] = (r * a + 127) ~/ 255;
      }
      out[o + 3] = a;
      o += 4;
    }
    return BitmapSource(
      width: width,
      height: height,
      opaque: opaque,
      bgra: out,
    );
  }

  static int _to8(num v) {
    if (v.isNaN || v <= 0) return 0;
    if (v >= 1) return 255;
    return (v * 255).round();
  }
}
