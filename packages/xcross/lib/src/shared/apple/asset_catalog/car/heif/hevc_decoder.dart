// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/hevc_bitstream.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/hevc_parameter_sets.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/hevc_picture.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/yuv_image.dart';

/// Pure-Dart decoder for the HEVC intra pictures HEIC stores (Main, Main 10,
/// Main Still Picture and the 4:0:0/4:2:2/4:4:4 range extensions profiles
/// where feasible).
@internal
abstract final class HevcDecoder {
  /// Decodes one coded picture. [parameterSets] are the raw VPS/SPS/PPS NAL
  /// units (no start codes, no length prefix) from the `hvcC` box; [sample]
  /// is the item data: NAL units each prefixed by a big-endian length of
  /// [nalLengthSize] bytes. Throws a [FormatException] describing the
  /// problem (unsupported feature, corrupt stream) without a file name.
  static YuvImage decode(
    List<Uint8List> parameterSets,
    Uint8List sample, {
    int nalLengthSize = 4,
  }) {
    if (nalLengthSize < 1 || nalLengthSize > 4) {
      throw FormatException('HEVC: invalid NAL length size $nalLengthSize');
    }
    final nals = <Uint8List>[...parameterSets];
    var pos = 0;
    while (pos < sample.length) {
      if (pos + nalLengthSize > sample.length) {
        throw const FormatException('HEVC: truncated NAL length');
      }
      var len = 0;
      for (var i = 0; i < nalLengthSize; i++) {
        len = (len << 8) | sample[pos + i];
      }
      pos += nalLengthSize;
      if (len > sample.length - pos) {
        throw const FormatException('HEVC: NAL unit exceeds the sample');
      }
      nals.add(Uint8List.sublistView(sample, pos, pos + len));
      pos += len;
    }
    return decodeNals(nals);
  }

  /// Splits an Annex B byte stream (start code delimited) into NAL units.
  @visibleForTesting
  static List<Uint8List> splitAnnexB(Uint8List data) {
    final out = <Uint8List>[];
    var start = -1;
    var i = 0;
    while (i + 2 < data.length) {
      if (data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 1) {
        if (start >= 0) {
          var end = i;
          while (end > start && data[end - 1] == 0) {
            end--;
          }
          out.add(Uint8List.sublistView(data, start, end));
        }
        i += 3;
        start = i;
      } else {
        i++;
      }
    }
    if (start >= 0 && start < data.length) {
      out.add(Uint8List.sublistView(data, start));
    }
    return out;
  }

  /// Decodes the first picture found in [nals] (raw NAL units).
  static YuvImage decodeNals(List<Uint8List> nals) {
    try {
      return _decodeNals(nals);
    } on FormatException {
      rethrow;
    } on Exception catch (e) {
      throw FormatException('HEVC: corrupt bitstream ($e)');
      // ignore: avoid_catching_errors
    } on Error catch (e) {
      if (e is OutOfMemoryError || e is StackOverflowError) rethrow;
      throw FormatException('HEVC: corrupt bitstream (${e.runtimeType})');
    }
  }

  static YuvImage _decodeNals(List<Uint8List> nals) {
    final spss = <int, HevcSps>{};
    final ppss = <int, HevcPps>{};
    HevcPictureDecoder? pic;
    HevcSliceHeader? lastIndependent;
    for (final raw in nals) {
      if (raw.isEmpty) continue;
      final nal = HevcNal.parse(raw);
      if (nal.layerId != 0) continue;
      final type = nal.type;
      if (type == 33) {
        final sps = HevcSps.parse(nal.rbsp);
        spss[sps.id] = sps;
      } else if (type == 34) {
        final pps = HevcPps.parse(nal.rbsp);
        ppss[pps.id] = pps;
      } else if (type <= 31) {
        if (type > 21) continue; // reserved VCL types
        if (type < 16) {
          throw const FormatException(
            'HEVC: non-IRAP pictures are not supported (intra pictures only)',
          );
        }
        final r = HevcBitReader(nal.rbsp);
        final first = nal.rbsp.isNotEmpty && (nal.rbsp[0] & 0x80) != 0;
        if (first && pic != null) break; // next picture
        if (pic == null) {
          if (!first) {
            throw const FormatException('HEVC: picture starts mid-frame');
          }
          // Peek the PPS id: skip first_slice flag (+ no_output flag).
          final peek = HevcBitReader(nal.rbsp, 2);
          final pps = ppss[peek.ue()];
          if (pps == null) throw const FormatException('HEVC: missing PPS');
          final sps = spss[pps.spsId];
          if (sps == null) throw const FormatException('HEVC: missing SPS');
          pic = HevcPictureDecoder(sps, pps);
        }
        final h = pic.parseHeader(r, type, lastIndependent);
        if (!h.dependent) lastIndependent = h;
        pic.decodeSegment(h, nal.rbsp);
      }
    }
    if (pic == null) {
      throw const FormatException('HEVC: no coded picture found');
    }
    if (pic.decodedCtbs != pic.wCtb * pic.hCtb) {
      throw const FormatException('HEVC: picture is missing slice data');
    }
    pic.applyLoopFilters();
    return _crop(pic);
  }

  static YuvImage _crop(HevcPictureDecoder pic) {
    final sps = pic.sps;
    if (sps.bitDepthY != sps.bitDepthC && sps.chromaFormatIdc != 0) {
      throw const FormatException(
        'HEVC: different luma and chroma bit depths are not supported',
      );
    }
    final w = sps.width - sps.confLeft - sps.confRight;
    final h = sps.height - sps.confTop - sps.confBottom;
    Uint16List cut(Uint16List src, int stride, int x0, int y0, int cw, int ch) {
      final out = Uint16List(cw * ch);
      for (var y = 0; y < ch; y++) {
        out.setRange(y * cw, y * cw + cw, src, (y0 + y) * stride + x0);
      }
      return out;
    }

    final chroma = switch (sps.chromaFormatIdc) {
      0 => ChromaFormat.monochrome,
      1 => ChromaFormat.yuv420,
      2 => ChromaFormat.yuv422,
      _ => ChromaFormat.yuv444,
    };
    final y = cut(pic.planes[0], sps.width, sps.confLeft, sps.confTop, w, h);
    var u = Uint16List(0);
    var v = Uint16List(0);
    if (chroma != ChromaFormat.monochrome) {
      final cw = w ~/ sps.subWidthC;
      final ch = h ~/ sps.subHeightC;
      final x0 = sps.confLeft ~/ sps.subWidthC;
      final y0 = sps.confTop ~/ sps.subHeightC;
      u = cut(pic.planes[1], pic.strides[1], x0, y0, cw, ch);
      v = cut(pic.planes[2], pic.strides[2], x0, y0, cw, ch);
    }
    return YuvImage(
      width: w,
      height: h,
      bitDepth: sps.bitDepthY,
      chroma: chroma,
      y: y,
      u: u,
      v: v,
      colorInfo: sps.colorInfo,
    );
  }
}
