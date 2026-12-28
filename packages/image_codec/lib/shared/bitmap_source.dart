// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:image_codec/shared/heif/heif_decoder.dart';
import 'package:image_codec/src/shared/color_profile.dart';

/// A decoded image as tightly packed, premultiplied 8-bit BGRA.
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

  /// Vector formats: rasterized through VectorImage, not decoded here.
  static const _vector = {'pdf': 'PDF', 'svg': 'SVG'};

  /// HEIF container extensions, decoded by [HeifDecoder].
  static const _heif = {'heic', 'heics', 'heif', 'heifs', 'hif', 'avif'};

  /// The lower-case extension of the file name of [path] ('' when none).
  static String extensionOf(String path) {
    final fileName = path.split(RegExp(r'[/\\]')).last;
    final dot = fileName.lastIndexOf('.');
    return dot < 0 ? '' : fileName.substring(dot + 1).toLowerCase();
  }

  /// Whether [bytes] are an ISO BMFF HEIF/AVIF file (`ftyp` with a HEIF
  /// brand), whatever the file is called.
  static bool isHeif(Uint8List bytes) {
    if (bytes.length < 12) return false;
    if (String.fromCharCodes(bytes, 4, 8) != 'ftyp') return false;
    final size = ByteData.sublistView(bytes).getUint32(0);
    final end = size < 16 || size > bytes.length ? 12 : size;
    const brands = {
      'heic', 'heix', 'heim', 'heis', 'hevc', 'hevx', 'mif1', 'msf1', //
      'avif', 'avis',
    };
    for (var o = 8; o + 4 <= end; o += 4) {
      if (o == 12) continue; // minor version
      if (brands.contains(String.fromCharCodes(bytes, o, o + 4))) return true;
    }
    return false;
  }

  /// Decodes [bytes] (PNG, JPEG, GIF, BMP, TIFF, WebP, TGA, ICO, HEIC, AVIF,
  /// ...) of the file [path]. Throws a [FormatException] naming [path] when
  /// it can't. Embedded ICC profiles are honored: colors are converted to
  /// sRGB like `actool` does; [onWarning] reports profiles that can't be.
  static BitmapSource decode(
    Uint8List bytes,
    String path, {
    void Function(String warning)? onWarning,
  }) {
    final ext = extensionOf(path);
    if (_heif.contains(ext) || isHeif(bytes)) {
      return HeifDecoder.decode(bytes, path);
    }
    final unsupported = _vector[ext];
    if (unsupported != null) {
      throw FormatException(
        '$path: $unsupported is a vector image, not a bitmap',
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
    final icc = decoded.iccProfile ?? image.iccProfile;
    ColorProfile? profile;
    if (icc != null) {
      try {
        profile = ColorProfile.parse(
          icc.decompressed(),
          path,
          onWarning: onWarning,
        );
      } on Object catch (error) {
        onWarning?.call('$path: unreadable ICC color profile ($error)');
      }
    }
    return fromImage(image, profile: profile);
  }

  /// Converts [image] (any format/channel count/palette) to premultiplied
  /// BGRA, scaling high bit-depth channels rather than truncating them.
  // ignore: prefer_constructors_over_static_methods
  static BitmapSource fromImage(img.Image image, {ColorProfile? profile}) {
    final width = image.width;
    final height = image.height;
    final out = Uint8List(width * height * 4);
    final palette = image.palette;
    final gray = palette == null && image.numChannels <= 2;
    // Pixels of a palette without alpha claim an alpha of 0.
    final solid = palette != null && palette.numChannels < 4;
    var opaque = true;
    var o = 0;
    for (final p in image) {
      final int r;
      final int g;
      final int b;
      if (profile != null) {
        final rn = p.rNormalized.toDouble();
        (r, g, b) = gray
            ? profile.convert(rn, rn, rn)
            : profile.convert(
                rn,
                p.gNormalized.toDouble(),
                p.bNormalized.toDouble(),
              );
      } else {
        r = _to8(p.rNormalized);
        g = gray ? r : _to8(p.gNormalized);
        b = gray ? r : _to8(p.bNormalized);
      }
      final a = solid ? 255 : _to8(p.aNormalized);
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
