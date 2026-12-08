// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_bits.dart';

/// Restoration types as used by FrameRestorationType / LrType.
@internal
abstract final class Av1Restore {
  static const none = 0;
  static const wiener = 1;
  static const sgrproj = 2;
  static const switchable = 3;
}

/// AV1 sequence header (spec 5.5).
@internal
final class Av1SequenceHeader {
  int profile = 0;
  bool stillPicture = false;
  bool reducedStillPictureHeader = false;
  bool timingInfoPresent = false;
  bool decoderModelInfoPresent = false;
  bool equalPictureInterval = false;
  int bufferRemovalTimeLength = 0;
  int framePresentationTimeLength = 0;
  int operatingPointIdc = 0;
  List<int> opIdc = const [0];
  List<bool> decoderModelPresentForOp = const [false];
  int frameWidthBits = 0;
  int frameHeightBits = 0;
  int maxFrameWidth = 0;
  int maxFrameHeight = 0;
  bool frameIdNumbersPresent = false;
  int deltaFrameIdLength = 0;
  int additionalFrameIdLength = 0;
  bool use128 = false;
  bool enableFilterIntra = false;
  bool enableIntraEdgeFilter = false;
  bool enableOrderHint = false;
  int orderHintBits = 0;
  int seqForceScreenContentTools = 2;
  int seqForceIntegerMv = 2;
  bool enableSuperres = false;
  bool enableCdef = false;
  bool enableRestoration = false;
  int bitDepth = 8;
  bool monochrome = false;
  int subX = 1;
  int subY = 1;
  int colorPrimaries = 2;
  int transferCharacteristics = 2;
  int matrixCoefficients = 2;
  bool colorDescriptionPresent = false;
  bool colorRange = false;
  bool separateUvDeltaQ = false;
  bool filmGrainParamsPresent = false;

  int get numPlanes => monochrome ? 1 : 3;

  static Av1SequenceHeader parse(Av1BitReader r) {
    final s = Av1SequenceHeader()
      ..profile = r.f(3)
      ..stillPicture = r.flag()
      ..reducedStillPictureHeader = r.flag();
    if (s.profile > 2) {
      throw FormatException('AV1: unsupported seq_profile ${s.profile}');
    }
    if (s.reducedStillPictureHeader) {
      r.f(5); // seq_level_idx[0]
    } else {
      s.timingInfoPresent = r.flag();
      var bufferDelayLength = 0;
      if (s.timingInfoPresent) {
        r
          ..f(32)
          ..f(32);
        s.equalPictureInterval = r.flag();
        if (s.equalPictureInterval) r.uvlc();
        s.decoderModelInfoPresent = r.flag();
        if (s.decoderModelInfoPresent) {
          bufferDelayLength = r.f(5) + 1;
          r.f(32);
          s
            ..bufferRemovalTimeLength = r.f(5) + 1
            ..framePresentationTimeLength = r.f(5) + 1;
        }
      }
      final initialDisplayDelayPresent = r.flag();
      final count = r.f(5) + 1;
      final idc = <int>[];
      final model = <bool>[];
      for (var i = 0; i < count; i++) {
        idc.add(r.f(12));
        final level = r.f(5);
        if (level > 7) r.f(1);
        var present = false;
        if (s.decoderModelInfoPresent) {
          present = r.flag();
          if (present) {
            r
              ..f(bufferDelayLength)
              ..f(bufferDelayLength)
              ..f(1);
          }
        }
        model.add(present);
        if (initialDisplayDelayPresent) {
          if (r.flag()) r.f(4);
        }
      }
      s
        ..opIdc = idc
        ..decoderModelPresentForOp = model
        ..operatingPointIdc = idc[0];
    }
    s
      ..frameWidthBits = r.f(4) + 1
      ..frameHeightBits = r.f(4) + 1;
    s
      ..maxFrameWidth = r.f(s.frameWidthBits) + 1
      ..maxFrameHeight = r.f(s.frameHeightBits) + 1;
    if (!s.reducedStillPictureHeader) s.frameIdNumbersPresent = r.flag();
    if (s.frameIdNumbersPresent) {
      s
        ..deltaFrameIdLength = r.f(4) + 2
        ..additionalFrameIdLength = r.f(3) + 1;
    }
    s
      ..use128 = r.flag()
      ..enableFilterIntra = r.flag()
      ..enableIntraEdgeFilter = r.flag();
    if (!s.reducedStillPictureHeader) {
      r
        ..f(1) // enable_interintra_compound
        ..f(1) // enable_masked_compound
        ..f(1) // enable_warped_motion
        ..f(1); // enable_dual_filter
      s.enableOrderHint = r.flag();
      if (s.enableOrderHint) {
        r
          ..f(1) // enable_jnt_comp
          ..f(1); // enable_ref_frame_mvs
      }
      if (r.flag()) {
        s.seqForceScreenContentTools = 2;
      } else {
        s.seqForceScreenContentTools = r.f(1);
      }
      if (s.seqForceScreenContentTools > 0) {
        if (r.flag()) {
          s.seqForceIntegerMv = 2;
        } else {
          s.seqForceIntegerMv = r.f(1);
        }
      } else {
        s.seqForceIntegerMv = 2;
      }
      if (s.enableOrderHint) s.orderHintBits = r.f(3) + 1;
    }
    s
      ..enableSuperres = r.flag()
      ..enableCdef = r.flag()
      ..enableRestoration = r.flag();
    _colorConfig(r, s);
    s.filmGrainParamsPresent = r.flag();
    return s;
  }

  static void _colorConfig(Av1BitReader r, Av1SequenceHeader s) {
    final highBitdepth = r.flag();
    if (s.profile == 2 && highBitdepth) {
      s.bitDepth = r.flag() ? 12 : 10;
    } else {
      s.bitDepth = highBitdepth ? 10 : 8;
    }
    s.monochrome = s.profile != 1 && r.flag();
    s.colorDescriptionPresent = r.flag();
    if (s.colorDescriptionPresent) {
      s
        ..colorPrimaries = r.f(8)
        ..transferCharacteristics = r.f(8)
        ..matrixCoefficients = r.f(8);
    }
    if (s.monochrome) {
      s
        ..colorRange = r.flag()
        ..subX = 1
        ..subY = 1;
      return;
    } else if (s.colorPrimaries == 1 &&
        s.transferCharacteristics == 13 &&
        s.matrixCoefficients == 0) {
      s
        ..colorRange = true
        ..subX = 0
        ..subY = 0;
    } else {
      s.colorRange = r.flag();
      if (s.profile == 0) {
        s
          ..subX = 1
          ..subY = 1;
      } else if (s.profile == 1) {
        s
          ..subX = 0
          ..subY = 0;
      } else if (s.bitDepth == 12) {
        s.subX = r.f(1);
        s.subY = s.subX == 1 ? r.f(1) : 0;
      } else {
        s
          ..subX = 1
          ..subY = 0;
      }
      if (s.subX == 1 && s.subY == 1) r.f(2); // chroma_sample_position
    }
    s.separateUvDeltaQ = r.flag();
  }
}

/// The parts of an uncompressed frame header an intra frame uses
/// (spec 5.9).
@internal
final class Av1FrameHeader {
  bool showExistingFrame = false;
  int frameType = 0;
  bool showFrame = true;
  bool showableFrame = false;
  bool errorResilientMode = false;
  bool disableCdfUpdate = false;
  bool allowScreenContentTools = false;
  bool forceIntegerMv = false;
  int frameWidth = 0;
  int frameHeight = 0;
  int upscaledWidth = 0;
  int renderWidth = 0;
  int renderHeight = 0;
  bool useSuperres = false;
  int superresDenom = 8;
  int miCols = 0;
  int miRows = 0;
  bool allowIntrabc = false;
  bool disableFrameEndUpdateCdf = true;

  // Tile info.
  int tileCols = 1;
  int tileRows = 1;
  int tileColsLog2 = 0;
  int tileRowsLog2 = 0;
  List<int> miColStarts = const [];
  List<int> miRowStarts = const [];
  int contextUpdateTileId = 0;
  int tileSizeBytes = 4;

  // Quantization.
  int baseQIdx = 0;
  int deltaQYDc = 0;
  int deltaQUDc = 0;
  int deltaQUAc = 0;
  int deltaQVDc = 0;
  int deltaQVAc = 0;
  bool usingQmatrix = false;
  int qmY = 15;
  int qmU = 15;
  int qmV = 15;

  // Segmentation.
  bool segmentationEnabled = false;
  final List<List<bool>> featureEnabled = List.generate(
    8,
    (_) => List.filled(8, false),
  );
  final List<List<int>> featureData = List.generate(
    8,
    (_) => List.filled(8, 0),
  );
  bool segIdPreSkip = false;
  int lastActiveSegId = 0;

  bool deltaQPresent = false;
  int deltaQRes = 0;
  bool deltaLfPresent = false;
  int deltaLfRes = 0;
  bool deltaLfMulti = false;

  bool codedLossless = false;
  bool allLossless = false;
  final List<bool> losslessArray = List.filled(8, false);
  final List<List<int>> segQmLevel = List.generate(
    3,
    (_) => List.filled(8, 15),
  );

  // Loop filter.
  final List<int> loopFilterLevel = [0, 0, 0, 0];
  int loopFilterSharpness = 0;
  bool loopFilterDeltaEnabled = false;
  final List<int> loopFilterRefDeltas = [1, 0, 0, 0, -1, 0, -1, -1];
  final List<int> loopFilterModeDeltas = [0, 0];

  // CDEF.
  int cdefDamping = 3;
  int cdefBits = 0;
  final List<int> cdefYPri = List.filled(8, 0);
  final List<int> cdefYSec = List.filled(8, 0);
  final List<int> cdefUvPri = List.filled(8, 0);
  final List<int> cdefUvSec = List.filled(8, 0);

  // Loop restoration.
  final List<int> frameRestorationType = [0, 0, 0];
  final List<int> loopRestorationSize = [256, 256, 256];
  bool usesLr = false;

  int txMode = 0;
  bool reducedTxSet = false;

  bool get frameIsIntra => frameType == 0 || frameType == 2;

  bool segFeatureActiveIdx(int idx, int feature) =>
      segmentationEnabled && featureEnabled[idx][feature];

  int getQIndex(bool ignoreDeltaQ, int segmentId, int currentQIndex) {
    if (segFeatureActiveIdx(segmentId, 0)) {
      final data = featureData[segmentId][0];
      var qindex = baseQIdx + data;
      if (!ignoreDeltaQ && deltaQPresent) qindex = currentQIndex + data;
      return qindex.clamp(0, 255);
    }
    if (!ignoreDeltaQ && deltaQPresent) return currentQIndex;
    return baseQIdx;
  }

  static const _segFeatureBits = [8, 6, 6, 6, 6, 3, 0, 0];
  static const _segFeatureSigned = [true, true, true, true, true, false];
  static const _segFeatureMax = [255, 63, 63, 63, 63, 7, 0, 0];

  /// Parses uncompressed_header() for [seq].
  static Av1FrameHeader parse(Av1BitReader r, Av1SequenceHeader seq) {
    final h = Av1FrameHeader();
    var idLen = 0;
    if (seq.frameIdNumbersPresent) {
      idLen = seq.additionalFrameIdLength + seq.deltaFrameIdLength;
    }
    if (seq.reducedStillPictureHeader) {
      h
        ..frameType = 0
        ..showFrame = true;
    } else {
      h.showExistingFrame = r.flag();
      if (h.showExistingFrame) {
        throw const FormatException(
          'AV1: show_existing_frame is not supported in still images',
        );
      }
      h
        ..frameType = r.f(2)
        ..showFrame = r.flag();
      if (!h.frameIsIntra) {
        throw const FormatException(
          'AV1: inter frames are not supported (only intra/key frames)',
        );
      }
      if (h.showFrame &&
          seq.decoderModelInfoPresent &&
          !seq.equalPictureInterval) {
        r.f(seq.framePresentationTimeLength);
      }
      if (!h.showFrame) h.showableFrame = r.flag();
      if (h.frameType == 3 || (h.frameType == 0 && h.showFrame)) {
        h.errorResilientMode = true;
      } else {
        h.errorResilientMode = r.flag();
      }
    }
    h.disableCdfUpdate = r.flag();
    if (seq.seqForceScreenContentTools == 2) {
      h.allowScreenContentTools = r.flag();
    } else {
      h.allowScreenContentTools = seq.seqForceScreenContentTools == 1;
    }
    if (h.allowScreenContentTools && seq.seqForceIntegerMv == 2) {
      r.f(1); // force_integer_mv, overridden for intra frames
    }
    h.forceIntegerMv = true;
    if (seq.frameIdNumbersPresent) r.f(idLen); // current_frame_id
    bool frameSizeOverride;
    if (seq.reducedStillPictureHeader) {
      frameSizeOverride = false;
    } else {
      frameSizeOverride = r.flag();
    }
    r.f(seq.orderHintBits); // order_hint
    if (seq.decoderModelInfoPresent) {
      if (r.flag()) {
        for (var op = 0; op < seq.opIdc.length; op++) {
          if (seq.decoderModelPresentForOp[op]) {
            final idc = seq.opIdc[op];
            // temporal_id and spatial_id are 0 without extension headers.
            if (idc == 0 || ((idc & 1) != 0 && (idc >> 8) & 1 != 0)) {
              r.f(seq.bufferRemovalTimeLength);
            }
          }
        }
      }
    }
    var refreshFrameFlags = 0xff;
    if (!(h.frameType == 0 && h.showFrame)) refreshFrameFlags = r.f(8);
    if (refreshFrameFlags != 0xff &&
        h.errorResilientMode &&
        seq.enableOrderHint) {
      for (var i = 0; i < 8; i++) {
        r.f(seq.orderHintBits);
      }
    }
    // frame_size()
    if (frameSizeOverride) {
      h
        ..frameWidth = r.f(seq.frameWidthBits) + 1
        ..frameHeight = r.f(seq.frameHeightBits) + 1;
    } else {
      h
        ..frameWidth = seq.maxFrameWidth
        ..frameHeight = seq.maxFrameHeight;
    }
    // superres_params()
    h.useSuperres = seq.enableSuperres && r.flag();
    h.superresDenom = h.useSuperres ? r.f(3) + 9 : 8;
    h.upscaledWidth = h.frameWidth;
    h.frameWidth =
        (h.upscaledWidth * 8 + (h.superresDenom ~/ 2)) ~/ h.superresDenom;
    h
      ..miCols = 2 * ((h.frameWidth + 7) >> 3)
      ..miRows = 2 * ((h.frameHeight + 7) >> 3);
    // render_size()
    if (r.flag()) {
      h
        ..renderWidth = r.f(16) + 1
        ..renderHeight = r.f(16) + 1;
    } else {
      h
        ..renderWidth = h.upscaledWidth
        ..renderHeight = h.frameHeight;
    }
    if (h.allowScreenContentTools && h.upscaledWidth == h.frameWidth) {
      h.allowIntrabc = r.flag();
    }
    if (seq.reducedStillPictureHeader || h.disableCdfUpdate) {
      h.disableFrameEndUpdateCdf = true;
    } else {
      h.disableFrameEndUpdateCdf = r.flag();
    }
    // setup_past_independence(): defaults already set.
    h.loopFilterDeltaEnabled = true;
    _tileInfo(r, seq, h);
    _quantizationParams(r, seq, h);
    _segmentationParams(r, h);
    if (h.baseQIdx > 0) h.deltaQPresent = r.flag();
    if (h.deltaQPresent) h.deltaQRes = r.f(2);
    if (h.deltaQPresent) {
      if (!h.allowIntrabc) h.deltaLfPresent = r.flag();
      if (h.deltaLfPresent) {
        h
          ..deltaLfRes = r.f(2)
          ..deltaLfMulti = r.flag();
      }
    }
    h.codedLossless = true;
    for (var seg = 0; seg < 8; seg++) {
      final qindex = h.getQIndex(true, seg, h.baseQIdx);
      final lossless =
          qindex == 0 &&
          h.deltaQYDc == 0 &&
          h.deltaQUAc == 0 &&
          h.deltaQUDc == 0 &&
          h.deltaQVAc == 0 &&
          h.deltaQVDc == 0;
      h.losslessArray[seg] = lossless;
      if (!lossless) h.codedLossless = false;
      if (h.usingQmatrix) {
        h.segQmLevel[0][seg] = lossless ? 15 : h.qmY;
        h.segQmLevel[1][seg] = lossless ? 15 : h.qmU;
        h.segQmLevel[2][seg] = lossless ? 15 : h.qmV;
      }
    }
    h.allLossless = h.codedLossless && h.frameWidth == h.upscaledWidth;
    _loopFilterParams(r, seq, h);
    _cdefParams(r, seq, h);
    _lrParams(r, seq, h);
    if (h.codedLossless) {
      h.txMode = 0;
    } else {
      h.txMode = r.flag() ? 2 : 1;
    }
    // frame_reference_mode(), skip_mode_params(): nothing for intra.
    h.reducedTxSet = r.flag();
    // global_motion_params(): nothing for intra frames.
    // film_grain_params(): parsed to find the end of the header, the
    // grain itself is not synthesized.
    if (seq.filmGrainParamsPresent && (h.showFrame || h.showableFrame)) {
      h.applyGrain = r.flag();
      if (h.applyGrain) _skipFilmGrain(r, seq);
    }
    return h;
  }

  bool applyGrain = false;

  static void _skipFilmGrain(Av1BitReader r, Av1SequenceHeader seq) {
    r.f(16); // grain_seed; update_grain is 1 for intra frames
    final numY = r.f(4);
    for (var i = 0; i < numY; i++) {
      r.f(16);
    }
    final csfl = !seq.monochrome && r.flag();
    var numCb = 0;
    var numCr = 0;
    if (!(seq.monochrome ||
        csfl ||
        (seq.subX == 1 && seq.subY == 1 && numY == 0))) {
      numCb = r.f(4);
      for (var i = 0; i < numCb; i++) {
        r.f(16);
      }
      numCr = r.f(4);
      for (var i = 0; i < numCr; i++) {
        r.f(16);
      }
    }
    r.f(2); // grain_scaling_minus_8
    final lag = r.f(2);
    final numPosLuma = 2 * lag * (lag + 1);
    var numPosChroma = numPosLuma;
    if (numY > 0) {
      numPosChroma = numPosLuma + 1;
      for (var i = 0; i < numPosLuma; i++) {
        r.f(8);
      }
    }
    if (csfl || numCb > 0) {
      for (var i = 0; i < numPosChroma; i++) {
        r.f(8);
      }
    }
    if (csfl || numCr > 0) {
      for (var i = 0; i < numPosChroma; i++) {
        r.f(8);
      }
    }
    r
      ..f(2)
      ..f(2);
    if (numCb > 0) r.f(25);
    if (numCr > 0) r.f(25);
    r
      ..f(1)
      ..f(1);
  }

  static int _tileLog2(int blkSize, int target) {
    var k = 0;
    while ((blkSize << k) < target) {
      k++;
    }
    return k;
  }

  static void _tileInfo(
    Av1BitReader r,
    Av1SequenceHeader seq,
    Av1FrameHeader h,
  ) {
    final sbCols = seq.use128 ? (h.miCols + 31) >> 5 : (h.miCols + 15) >> 4;
    final sbRows = seq.use128 ? (h.miRows + 31) >> 5 : (h.miRows + 15) >> 4;
    final sbShift = seq.use128 ? 5 : 4;
    final sbSize = sbShift + 2;
    final maxTileWidthSb = 4096 >> sbSize;
    var maxTileAreaSb = (4096 * 2304) >> (2 * sbSize);
    final minLog2TileCols = _tileLog2(maxTileWidthSb, sbCols);
    final maxLog2TileCols = _tileLog2(1, sbCols < 64 ? sbCols : 64);
    final maxLog2TileRows = _tileLog2(1, sbRows < 64 ? sbRows : 64);
    final t = _tileLog2(maxTileAreaSb, sbRows * sbCols);
    final minLog2Tiles = minLog2TileCols > t ? minLog2TileCols : t;
    final colStarts = <int>[];
    final rowStarts = <int>[];
    if (r.flag()) {
      h.tileColsLog2 = minLog2TileCols;
      while (h.tileColsLog2 < maxLog2TileCols) {
        if (r.flag()) {
          h.tileColsLog2++;
        } else {
          break;
        }
      }
      final tileWidthSb =
          (sbCols + (1 << h.tileColsLog2) - 1) >> h.tileColsLog2;
      for (var startSb = 0; startSb < sbCols; startSb += tileWidthSb) {
        colStarts.add(startSb << sbShift);
      }
      colStarts.add(h.miCols);
      h.tileCols = colStarts.length - 1;
      final minLog2TileRows = minLog2Tiles - h.tileColsLog2 > 0
          ? minLog2Tiles - h.tileColsLog2
          : 0;
      h.tileRowsLog2 = minLog2TileRows;
      while (h.tileRowsLog2 < maxLog2TileRows) {
        if (r.flag()) {
          h.tileRowsLog2++;
        } else {
          break;
        }
      }
      final tileHeightSb =
          (sbRows + (1 << h.tileRowsLog2) - 1) >> h.tileRowsLog2;
      for (var startSb = 0; startSb < sbRows; startSb += tileHeightSb) {
        rowStarts.add(startSb << sbShift);
      }
      rowStarts.add(h.miRows);
      h.tileRows = rowStarts.length - 1;
    } else {
      var widestTileSb = 0;
      var startSb = 0;
      while (startSb < sbCols) {
        colStarts.add(startSb << sbShift);
        final rem = sbCols - startSb;
        final maxWidth = rem < maxTileWidthSb ? rem : maxTileWidthSb;
        final sizeSb = r.ns(maxWidth) + 1;
        if (sizeSb > widestTileSb) widestTileSb = sizeSb;
        startSb += sizeSb;
      }
      colStarts.add(h.miCols);
      h
        ..tileCols = colStarts.length - 1
        ..tileColsLog2 = _tileLog2(1, colStarts.length - 1);
      if (minLog2Tiles > 0) {
        maxTileAreaSb = (sbRows * sbCols) >> (minLog2Tiles + 1);
      } else {
        maxTileAreaSb = sbRows * sbCols;
      }
      var maxTileHeightSb = maxTileAreaSb ~/ widestTileSb;
      if (maxTileHeightSb < 1) maxTileHeightSb = 1;
      startSb = 0;
      while (startSb < sbRows) {
        rowStarts.add(startSb << sbShift);
        final rem = sbRows - startSb;
        final maxHeight = rem < maxTileHeightSb ? rem : maxTileHeightSb;
        startSb += r.ns(maxHeight) + 1;
      }
      rowStarts.add(h.miRows);
      h
        ..tileRows = rowStarts.length - 1
        ..tileRowsLog2 = _tileLog2(1, rowStarts.length - 1);
    }
    h
      ..miColStarts = colStarts
      ..miRowStarts = rowStarts;
    if (h.tileColsLog2 > 0 || h.tileRowsLog2 > 0) {
      h
        ..contextUpdateTileId = r.f(h.tileRowsLog2 + h.tileColsLog2)
        ..tileSizeBytes = r.f(2) + 1;
    }
  }

  static int _readDeltaQ(Av1BitReader r) => r.flag() ? r.su(7) : 0;

  static void _quantizationParams(
    Av1BitReader r,
    Av1SequenceHeader seq,
    Av1FrameHeader h,
  ) {
    h
      ..baseQIdx = r.f(8)
      ..deltaQYDc = _readDeltaQ(r);
    if (seq.numPlanes > 1) {
      final diffUvDelta = seq.separateUvDeltaQ && r.flag();
      h
        ..deltaQUDc = _readDeltaQ(r)
        ..deltaQUAc = _readDeltaQ(r);
      if (diffUvDelta) {
        h
          ..deltaQVDc = _readDeltaQ(r)
          ..deltaQVAc = _readDeltaQ(r);
      } else {
        h
          ..deltaQVDc = h.deltaQUDc
          ..deltaQVAc = h.deltaQUAc;
      }
    }
    h.usingQmatrix = r.flag();
    if (h.usingQmatrix) {
      h
        ..qmY = r.f(4)
        ..qmU = r.f(4);
      h.qmV = seq.separateUvDeltaQ ? r.f(4) : h.qmU;
    }
  }

  static void _segmentationParams(Av1BitReader r, Av1FrameHeader h) {
    h.segmentationEnabled = r.flag();
    if (h.segmentationEnabled) {
      // primary_ref_frame is always PRIMARY_REF_NONE for intra frames:
      // update_map = 1, temporal_update = 0, update_data = 1.
      for (var i = 0; i < 8; i++) {
        for (var j = 0; j < 8; j++) {
          final enabled = r.flag();
          h.featureEnabled[i][j] = enabled;
          var clipped = 0;
          if (enabled) {
            final bits = _segFeatureBits[j];
            final limit = _segFeatureMax[j];
            if (j < _segFeatureSigned.length && _segFeatureSigned[j]) {
              clipped = r.su(1 + bits).clamp(-limit, limit);
            } else {
              clipped = r.f(bits).clamp(0, limit);
            }
          }
          h.featureData[i][j] = clipped;
        }
      }
    }
    h
      ..segIdPreSkip = false
      ..lastActiveSegId = 0;
    for (var i = 0; i < 8; i++) {
      for (var j = 0; j < 8; j++) {
        if (h.featureEnabled[i][j]) {
          h.lastActiveSegId = i;
          if (j >= 5) h.segIdPreSkip = true;
        }
      }
    }
  }

  static void _loopFilterParams(
    Av1BitReader r,
    Av1SequenceHeader seq,
    Av1FrameHeader h,
  ) {
    if (h.codedLossless || h.allowIntrabc) return;
    h.loopFilterLevel[0] = r.f(6);
    h.loopFilterLevel[1] = r.f(6);
    if (seq.numPlanes > 1) {
      if (h.loopFilterLevel[0] != 0 || h.loopFilterLevel[1] != 0) {
        h.loopFilterLevel[2] = r.f(6);
        h.loopFilterLevel[3] = r.f(6);
      }
    }
    h
      ..loopFilterSharpness = r.f(3)
      ..loopFilterDeltaEnabled = r.flag();
    if (h.loopFilterDeltaEnabled) {
      if (r.flag()) {
        for (var i = 0; i < 8; i++) {
          if (r.flag()) h.loopFilterRefDeltas[i] = r.su(7);
        }
        for (var i = 0; i < 2; i++) {
          if (r.flag()) h.loopFilterModeDeltas[i] = r.su(7);
        }
      }
    }
  }

  static void _cdefParams(
    Av1BitReader r,
    Av1SequenceHeader seq,
    Av1FrameHeader h,
  ) {
    if (h.codedLossless || h.allowIntrabc || !seq.enableCdef) {
      h
        ..cdefBits = 0
        ..cdefDamping = 3;
      return;
    }
    h
      ..cdefDamping = r.f(2) + 3
      ..cdefBits = r.f(2);
    for (var i = 0; i < (1 << h.cdefBits); i++) {
      h.cdefYPri[i] = r.f(4);
      h.cdefYSec[i] = r.f(2);
      if (h.cdefYSec[i] == 3) h.cdefYSec[i]++;
      if (seq.numPlanes > 1) {
        h.cdefUvPri[i] = r.f(4);
        h.cdefUvSec[i] = r.f(2);
        if (h.cdefUvSec[i] == 3) h.cdefUvSec[i]++;
      }
    }
  }

  static const _remapLrType = [
    Av1Restore.none,
    Av1Restore.switchable,
    Av1Restore.wiener,
    Av1Restore.sgrproj,
  ];

  static void _lrParams(
    Av1BitReader r,
    Av1SequenceHeader seq,
    Av1FrameHeader h,
  ) {
    if (h.allLossless || h.allowIntrabc || !seq.enableRestoration) return;
    var usesChromaLr = false;
    for (var i = 0; i < seq.numPlanes; i++) {
      final t = _remapLrType[r.f(2)];
      h.frameRestorationType[i] = t;
      if (t != Av1Restore.none) {
        h.usesLr = true;
        if (i > 0) usesChromaLr = true;
      }
    }
    if (h.usesLr) {
      var shift = 0;
      if (seq.use128) {
        shift = r.f(1) + 1;
      } else {
        shift = r.f(1);
        if (shift != 0) shift += r.f(1);
      }
      h.loopRestorationSize[0] = 256 >> (2 - shift);
      var uvShift = 0;
      if (seq.subX == 1 && seq.subY == 1 && usesChromaLr) uvShift = r.f(1);
      h.loopRestorationSize[1] = h.loopRestorationSize[0] >> uvShift;
      h.loopRestorationSize[2] = h.loopRestorationSize[0] >> uvShift;
    }
  }
}
