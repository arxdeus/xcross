// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_bits.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_film_grain.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_frame.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_headers.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_postfilter.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/yuv_image.dart';

/// Pure-Dart decoder for the AV1 intra frames AVIF stores (Main, High and
/// Professional profiles where feasible, 8/10/12-bit).
@internal
abstract final class Av1Decoder {
  /// Decodes one frame. [configObus] are the `configOBUs` of the `av1C`
  /// box (may be empty, usually a sequence header); [sample] is the item
  /// data: a low-overhead bitstream of OBUs (sequence header, frame).
  /// Film grain (if signalled) is synthesized unless [applyFilmGrain] is
  /// false, matching dav1d and ImageIO defaults.
  /// Throws a [FormatException] describing the problem without a file name.
  static YuvImage decode(
    Uint8List configObus,
    Uint8List sample, {
    bool applyFilmGrain = true,
  }) {
    try {
      return _decode(configObus, sample, applyFilmGrain);
    } on FormatException {
      rethrow;
    } on Exception catch (e) {
      throw FormatException('AV1: corrupt bitstream ($e)');
      // ignore: avoid_catching_errors
    } on Error catch (e) {
      if (e is OutOfMemoryError || e is StackOverflowError) rethrow;
      throw FormatException('AV1: corrupt bitstream (${e.runtimeType})');
    }
  }

  static YuvImage _decode(
    Uint8List configObus,
    Uint8List sample,
    bool applyFilmGrain,
  ) {
    Av1SequenceHeader? seq;
    Av1FrameDecoder? decoder;
    var nextTile = 0;
    for (final data in [configObus, sample]) {
      var pos = 0;
      while (pos < data.length) {
        final header = data[pos++];
        if (header & 0x81 != 0) {
          throw const FormatException('AV1: invalid OBU header');
        }
        final type = (header >> 3) & 15;
        if (header & 4 != 0) {
          if (pos >= data.length) {
            throw const FormatException('AV1: missing OBU extension');
          }
          pos++;
        }
        var end = data.length;
        if (header & 2 != 0) {
          final (size, n) = readLeb128(data, pos, end);
          pos += n;
          end = pos + size;
          if (end > data.length) {
            throw const FormatException('AV1: truncated OBU payload');
          }
        }
        final r = Av1BitReader(data, pos, end);
        if (type == 1) {
          seq = Av1SequenceHeader.parse(r);
        }
        if (type == 3 || type == 6) {
          if (seq == null) {
            throw const FormatException('AV1: missing sequence header');
          }
          if (decoder != null) {
            throw const FormatException('AV1: multiple frames in image item');
          }
          final f = Av1FrameHeader.parse(r, seq);
          if (f.upscaledWidth > 16384 ||
              f.frameHeight > 16384 ||
              f.upscaledWidth * f.frameHeight > 64 * 1024 * 1024) {
            throw const FormatException('AV1: frame exceeds pixel limit');
          }
          decoder = Av1FrameDecoder(seq, f);
          if (type == 6) r.byteAlign();
        }
        if (type == 4 || type == 6) {
          if (decoder == null) {
            throw const FormatException('AV1: tile without frame header');
          }
          final f = decoder.fh;
          final count = f.tileRows * f.tileCols;
          var first = 0;
          var last = count - 1;
          if (count > 1 && r.flag()) {
            final bits = f.tileRowsLog2 + f.tileColsLog2;
            first = r.f(bits);
            last = r.f(bits);
          }
          if (first != nextTile || last < first || last >= count) {
            throw const FormatException('AV1: invalid tile group range');
          }
          r.byteAlign();
          for (var tile = first; tile <= last; tile++) {
            final size = tile == last
                ? end - r.bytePosition
                : r.le(f.tileSizeBytes) + 1;
            final start = r.bytePosition;
            if (size <= 0 || start + size > end) {
              throw const FormatException('AV1: invalid tile size');
            }
            decoder.decodeTile(
              data,
              start,
              size,
              tile ~/ f.tileCols,
              tile % f.tileCols,
            );
            r.seekByte(start + size);
          }
          nextTile = last + 1;
        }
        pos = end;
      }
    }
    if (decoder == null ||
        nextTile != decoder.fh.tileCols * decoder.fh.tileRows) {
      throw const FormatException('AV1: incomplete frame');
    }
    final d = decoder;
    final f = d.fh;
    final s = d.seq;
    d.loopFilter();
    final padded = <Av1Plane>[];
    for (var i = 0; i < s.numPlanes; i++) {
      final p = Av1Plane(
        f.miCols * 4 >> (i == 0 ? 0 : s.subX),
        f.miRows * 4 >> (i == 0 ? 0 : s.subY),
      );
      for (var y = 0; y < p.height; y++) {
        p.data.setRange(
          y * p.width,
          (y + 1) * p.width,
          d.planes[i],
          y * d.planeStride[i],
        );
      }
      padded.add(p);
    }
    final out = av1PostFilter(
      padded,
      Av1PostFilterParams(
        bitDepth: s.bitDepth,
        subX: s.subX,
        subY: s.subY,
        numPlanes: s.numPlanes,
        miRows: f.miRows,
        miCols: f.miCols,
        frameWidth: f.frameWidth,
        frameHeight: f.frameHeight,
        upscaledWidth: f.upscaledWidth,
        useSuperres: f.useSuperres,
        superresDenom: f.superresDenom,
        cdefEnabled: s.enableCdef && !f.codedLossless && !f.allowIntrabc,
        cdefDamping: f.cdefDamping,
        cdefYPri: f.cdefYPri,
        cdefYSec: f.cdefYSec,
        cdefUvPri: f.cdefUvPri,
        cdefUvSec: f.cdefUvSec,
        cdefIdx: d.cdefIdx,
        skip: d.skips,
        frameRestorationType: f.frameRestorationType,
        loopRestorationSize: f.loopRestorationSize,
        lrType: d.lrType,
        lrWiener: d.lrWiener,
        lrSgrSet: d.lrSgrSet,
        lrSgrXqd: d.lrSgrXqd,
      ),
    );
    final grain = f.filmGrain;
    if (grain != null && applyFilmGrain) {
      av1ApplyFilmGrain(
        grain,
        planes: [for (final p in out) p.data],
        strides: [for (final p in out) p.stride],
        width: f.upscaledWidth,
        height: f.frameHeight,
        bitDepth: s.bitDepth,
        subX: s.subX,
        subY: s.subY,
        numPlanes: s.numPlanes,
        identityMatrix: s.matrixCoefficients == 0,
      );
    }
    final width = math.min(f.renderWidth, f.upscaledWidth);
    final height = math.min(f.renderHeight, f.frameHeight);
    Uint16List plane(int i) {
      if (i >= s.numPlanes) return Uint16List(0);
      final sx = i == 0 ? 0 : s.subX;
      final sy = i == 0 ? 0 : s.subY;
      final w = (width + sx) >> sx;
      final h = (height + sy) >> sy;
      final p = out[i];
      if (p.stride == w && p.data.length == w * h) return p.data;
      final a = Uint16List(w * h);
      for (var y = 0; y < h; y++) {
        a.setRange(y * w, (y + 1) * w, p.data, y * p.stride);
      }
      return a;
    }

    return YuvImage(
      width: width,
      height: height,
      bitDepth: s.bitDepth,
      chroma: s.monochrome
          ? ChromaFormat.monochrome
          : s.subX == 0
          ? ChromaFormat.yuv444
          : s.subY == 0
          ? ChromaFormat.yuv422
          : ChromaFormat.yuv420,
      y: plane(0),
      u: plane(1),
      v: plane(2),
      colorInfo: YuvColorInfo(
        colourPrimaries: s.colorDescriptionPresent ? s.colorPrimaries : null,
        transferCharacteristics: s.colorDescriptionPresent
            ? s.transferCharacteristics
            : null,
        matrixCoefficients: s.colorDescriptionPresent
            ? s.matrixCoefficients
            : null,
        fullRange: s.colorRange,
      ),
    );
  }
}
