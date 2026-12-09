// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:image_codec/shared/bitmap_source.dart';
import 'package:image_codec/src/shared/heif/av1_decoder.dart';
import 'package:image_codec/src/shared/heif/heif_container.dart';
import 'package:image_codec/src/shared/heif/hevc_decoder.dart';
import 'package:meta/meta.dart';

/// Decodes the primary image of a HEIF file: HEIC (HEVC) and AVIF (AV1),
/// including grid images, alpha auxiliary images, `irot`/`imir`/`clap`
/// transforms and `colr`/bitstream YCbCr matrices.
abstract final class HeifDecoder {
  /// Whether [bytes] start with an ISOBMFF `ftyp` box (content sniffing for
  /// HEIC/HEIF/AVIF regardless of the file extension).
  static bool sniff(Uint8List bytes) =>
      bytes.length >= 12 &&
      bytes[4] == 0x66 &&
      bytes[5] == 0x74 &&
      bytes[6] == 0x79 &&
      bytes[7] == 0x70;

  /// Throws a [FormatException] whose message starts with [path].
  static BitmapSource decode(Uint8List bytes, String path) => decodeWith(
    bytes,
    path,
    hevc: (ps, sample, n) => HevcDecoder.decode(ps, sample, nalLengthSize: n),
    av1: Av1Decoder.decode,
  );

  /// [decode] with injectable codecs, for tests.
  @visibleForTesting
  static BitmapSource decodeWith(
    Uint8List bytes,
    String path, {
    required HevcDecodeFn hevc,
    required Av1DecodeFn av1,
  }) {
    try {
      final file = HeifFile.parse(bytes);
      return HeifRenderer(file, hevc, av1).renderPrimary();
    } on FormatException catch (e) {
      throw FormatException('$path: ${e.message}');
      // The codec stubs and typed-data views signal with errors.
      // ignore: avoid_catching_errors
    } on UnimplementedError catch (e) {
      throw FormatException(
        '$path: unsupported HEIF image: ${e.message ?? 'codec not available'}',
      );
      // ignore: avoid_catching_errors
    } on RangeError {
      throw FormatException('$path: truncated or corrupt HEIF file');
      // Anything else a corrupt file trips in the parsers or codecs
      // (StateError, ArgumentError, TypeError, ...), but not running out
      // of memory, is reported the same way.
      // ignore: avoid_catching_errors
    } on Error catch (e) {
      if (e is OutOfMemoryError) rethrow;
      throw FormatException('$path: corrupt HEIF file ($e)');
    }
  }
}
