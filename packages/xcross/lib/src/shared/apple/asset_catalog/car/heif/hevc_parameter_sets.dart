// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/hevc_bitstream.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/yuv_image.dart';

Never _unsupported(String feature) =>
    throw FormatException('HEVC: $feature is not supported');

/// Scaling factors per sizeId (0..3: 4x4..32x32) and matrixId (0..5),
/// each a row-major `n*n` table indexed `y * n + x`.
@internal
final class HevcScalingList {
  HevcScalingList._(this.factors);

  /// Default lists (Table 7-5 / 7-6).
  factory HevcScalingList.defaults() {
    final lists = List.generate(
      4,
      (s) => List.generate(6, (m) => _defaultList(s, m)),
    );
    final dc = List.generate(4, (_) => List.filled(6, 16));
    return HevcScalingList._(_derive(lists, dc));
  }

  factory HevcScalingList.parse(HevcBitReader r) {
    final lists = List.generate(4, (_) => List<Uint8List>.filled(6, _flat16));
    final dc = List.generate(4, (_) => List.filled(6, 16));
    for (var sizeId = 0; sizeId < 4; sizeId++) {
      final step = sizeId == 3 ? 3 : 1;
      for (var matrixId = 0; matrixId < 6; matrixId += step) {
        if (!r.flag()) {
          final delta = r.ue();
          if (delta == 0) {
            lists[sizeId][matrixId] = _defaultList(sizeId, matrixId);
            dc[sizeId][matrixId] = 16;
          } else {
            final ref = matrixId - delta * step;
            if (ref < 0) {
              throw const FormatException('HEVC: invalid scaling list ref');
            }
            lists[sizeId][matrixId] = lists[sizeId][ref];
            dc[sizeId][matrixId] = dc[sizeId][ref];
          }
        } else {
          var next = 8;
          final coefNum = sizeId == 0 ? 16 : 64;
          if (sizeId > 1) {
            next = r.se() + 8;
            dc[sizeId][matrixId] = next;
          }
          final list = Uint8List(coefNum);
          for (var i = 0; i < coefNum; i++) {
            next = (next + r.se() + 256) % 256;
            list[i] = next;
          }
          lists[sizeId][matrixId] = list;
        }
      }
    }
    // 32x32 chroma matrices (4:4:4) come from the 16x16 ones (7.3.4).
    for (final m in const [1, 2, 4, 5]) {
      lists[3][m] = lists[2][m];
      dc[3][m] = dc[2][m];
    }
    return HevcScalingList._(_derive(lists, dc));
  }

  /// `factors[sizeId][matrixId]`.
  final List<List<Uint8List>> factors;

  static final Uint8List _flat16 = Uint8List(16)..fillRange(0, 16, 16);

  static Uint8List _defaultList(int sizeId, int matrixId) {
    if (sizeId == 0) return _flat16;
    return Uint8List.fromList(matrixId < 3 ? _defaultIntra : _defaultInter);
  }

  static List<List<Uint8List>> _derive(
    List<List<Uint8List>> lists,
    List<List<int>> dc,
  ) {
    final diag4 = hevcScanOrder(2, 0);
    final diag8 = hevcScanOrder(3, 0);
    return List.generate(4, (sizeId) {
      final n = 4 << sizeId;
      return List.generate(6, (matrixId) {
        final list = lists[sizeId][matrixId];
        final out = Uint8List(n * n);
        if (sizeId == 0) {
          for (var i = 0; i < 16; i++) {
            out[diag4[i * 2 + 1] * 4 + diag4[i * 2]] = list[i];
          }
          return out;
        }
        final ratio = n ~/ 8;
        for (var i = 0; i < 64; i++) {
          final x0 = diag8[i * 2] * ratio;
          final y0 = diag8[i * 2 + 1] * ratio;
          for (var dy = 0; dy < ratio; dy++) {
            for (var dx = 0; dx < ratio; dx++) {
              out[(y0 + dy) * n + x0 + dx] = list[i];
            }
          }
        }
        if (sizeId > 1) out[0] = dc[sizeId][matrixId];
        return out;
      });
    });
  }

  static const _defaultIntra = [
    16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 17, 16, 17, 16, 17, 18, //
    17, 18, 18, 17, 18, 21, 19, 20, 21, 20, 19, 21, 24, 22, 22, 24,
    24, 22, 22, 24, 25, 25, 27, 30, 27, 25, 25, 29, 31, 35, 35, 31,
    29, 36, 41, 44, 41, 36, 47, 54, 54, 47, 65, 70, 65, 88, 88, 115,
  ];
  static const _defaultInter = [
    16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 17, 17, 17, 17, 17, 18, //
    18, 18, 18, 18, 18, 20, 20, 20, 20, 20, 20, 20, 24, 24, 24, 24,
    24, 24, 24, 24, 25, 25, 25, 25, 25, 25, 25, 28, 28, 28, 28, 28,
    28, 33, 33, 33, 33, 33, 41, 41, 41, 41, 54, 54, 54, 71, 71, 91,
  ];
}

final Map<int, Uint8List> _scanCache = {};

/// Scan order (6.5.3-6.5.5) for a `1 << log2` block: interleaved (x, y)
/// pairs. scanIdx 0 up-right diagonal, 1 horizontal, 2 vertical.
@internal
Uint8List hevcScanOrder(int log2, int scanIdx) =>
    _scanCache.putIfAbsent(log2 * 4 + scanIdx, () {
      final n = 1 << log2;
      final out = Uint8List(n * n * 2);
      var i = 0;
      void put(int x, int y) {
        out[i++] = x;
        out[i++] = y;
      }

      switch (scanIdx) {
        case 0:
          var x = 0;
          var y = 0;
          var stop = false;
          while (!stop) {
            while (y >= 0) {
              if (x < n && y < n) put(x, y);
              y--;
              x++;
            }
            y = x;
            x = 0;
            if (i >= out.length) stop = true;
          }
        case 1:
          for (var y = 0; y < n; y++) {
            for (var x = 0; x < n; x++) {
              put(x, y);
            }
          }
        default:
          for (var x = 0; x < n; x++) {
            for (var y = 0; y < n; y++) {
              put(x, y);
            }
          }
      }
      return out;
    });

void _profileTierLevel(HevcBitReader r, int maxSubLayersMinus1) {
  r.skip(96);
  final profile = List.filled(8, false);
  final level = List.filled(8, false);
  for (var i = 0; i < maxSubLayersMinus1; i++) {
    profile[i] = r.flag();
    level[i] = r.flag();
  }
  if (maxSubLayersMinus1 > 0) {
    for (var i = maxSubLayersMinus1; i < 8; i++) {
      r.skip(2);
    }
  }
  for (var i = 0; i < maxSubLayersMinus1; i++) {
    if (profile[i]) r.skip(88);
    if (level[i]) r.skip(8);
  }
}

/// Parses `st_ref_pic_set(idx)` and returns NumDeltaPocs[idx].
@internal
int hevcParseShortTermRps(
  HevcBitReader r,
  int idx,
  int numSets,
  List<int> numDeltaPocs,
) {
  var inter = false;
  if (idx != 0) inter = r.flag();
  if (inter) {
    var deltaIdx = 1;
    if (idx == numSets) deltaIdx = r.ue() + 1;
    r
      ..flag()
      ..ue();
    final ref = idx - deltaIdx;
    if (ref < 0 || ref >= numDeltaPocs.length) {
      throw const FormatException('HEVC: invalid short-term RPS reference');
    }
    var count = 0;
    for (var j = 0; j <= numDeltaPocs[ref]; j++) {
      final used = r.flag();
      var useDelta = true;
      if (!used) useDelta = r.flag();
      if (useDelta) count++;
    }
    return count;
  }
  final neg = r.ue();
  final pos = r.ue();
  if (neg + pos > 32) {
    throw const FormatException('HEVC: invalid short-term RPS');
  }
  for (var i = 0; i < neg + pos; i++) {
    r
      ..ue()
      ..flag();
  }
  return neg + pos;
}

/// Sequence parameter set (7.3.2.2).
@internal
final class HevcSps {
  HevcSps.parse(Uint8List rbsp) {
    final r = HevcBitReader(rbsp)..skip(4);
    final maxSubLayersMinus1 = r.bits(3);
    r.skip(1);
    _profileTierLevel(r, maxSubLayersMinus1);
    id = r.ue();
    if (id > 15) throw const FormatException('HEVC: invalid SPS id');
    chromaFormatIdc = r.ue();
    if (chromaFormatIdc > 3) {
      throw const FormatException('HEVC: invalid chroma_format_idc');
    }
    if (chromaFormatIdc == 3 && r.flag()) {
      _unsupported('separate_colour_plane_flag');
    }
    width = r.ue();
    height = r.ue();
    if (width == 0 || height == 0 || width > 16888 || height > 16888) {
      throw FormatException('HEVC: invalid picture size ${width}x$height');
    }
    if (r.flag()) {
      final sw = subWidthC;
      final sh = subHeightC;
      confLeft = r.ue() * sw;
      confRight = r.ue() * sw;
      confTop = r.ue() * sh;
      confBottom = r.ue() * sh;
      if (confLeft + confRight >= width || confTop + confBottom >= height) {
        throw const FormatException('HEVC: invalid conformance window');
      }
    }
    bitDepthY = r.ue() + 8;
    bitDepthC = r.ue() + 8;
    if (bitDepthY > 12 || bitDepthC > 12) {
      _unsupported('bit depth above 12');
    }
    log2MaxPocLsb = r.ue() + 4;
    final orderingAll = r.flag();
    for (
      var i = orderingAll ? 0 : maxSubLayersMinus1;
      i <= maxSubLayersMinus1;
      i++
    ) {
      r
        ..ue()
        ..ue()
        ..ue();
    }
    log2MinCbSize = r.ue() + 3;
    log2CtbSize = log2MinCbSize + r.ue();
    log2MinTbSize = r.ue() + 2;
    log2MaxTbSize = log2MinTbSize + r.ue();
    if (log2CtbSize > 6 ||
        log2CtbSize < 4 ||
        log2MaxTbSize > 5 ||
        log2MaxTbSize > log2CtbSize ||
        log2MinTbSize >= log2MinCbSize) {
      throw const FormatException('HEVC: invalid block sizes in SPS');
    }
    final minCb = 1 << log2MinCbSize;
    if (width % minCb != 0 ||
        height % minCb != 0 ||
        width * height > 40 * 1024 * 1024) {
      throw const FormatException('HEVC: invalid or oversized coded picture');
    }
    r.ue();
    maxTransformHierarchyDepthIntra = r.ue();
    scalingListEnabled = r.flag();
    if (scalingListEnabled) {
      scalingList = r.flag()
          ? HevcScalingList.parse(r)
          : HevcScalingList.defaults();
    }
    r.flag(); // amp_enabled_flag
    saoEnabled = r.flag();
    pcmEnabled = r.flag();
    if (pcmEnabled) {
      pcmBitDepthY = r.bits(4) + 1;
      pcmBitDepthC = r.bits(4) + 1;
      log2MinPcmCbSize = r.ue() + 3;
      log2MaxPcmCbSize = log2MinPcmCbSize + r.ue();
      pcmLoopFilterDisabled = r.flag();
    }
    numShortTermRefPicSets = r.ue();
    if (numShortTermRefPicSets > 64) {
      throw const FormatException('HEVC: invalid num_short_term_ref_pic_sets');
    }
    for (var i = 0; i < numShortTermRefPicSets; i++) {
      numDeltaPocs.add(
        hevcParseShortTermRps(r, i, numShortTermRefPicSets, numDeltaPocs),
      );
    }
    longTermRefPicsPresent = r.flag();
    if (longTermRefPicsPresent) {
      numLongTermRefPicsSps = r.ue();
      if (numLongTermRefPicsSps > 32) {
        throw const FormatException('HEVC: too many long-term references');
      }
      for (var i = 0; i < numLongTermRefPicsSps; i++) {
        r
          ..skip(log2MaxPocLsb)
          ..skip(1);
      }
    }
    temporalMvpEnabled = r.flag();
    strongIntraSmoothing = r.flag();
    if (r.flag()) _parseVui(r, maxSubLayersMinus1);
    if (r.flag()) {
      final range = r.flag();
      r.skip(2); // multilayer, 3d
      final scc = r.flag();
      r.skip(4);
      if (range) {
        transformSkipRotation = r.flag();
        transformSkipContext = r.flag();
        implicitRdpcm = r.flag();
        r.flag(); // explicit_rdpcm_enabled_flag: inter only
        if (r.flag()) _unsupported('extended_precision_processing_flag');
        intraSmoothingDisabled = r.flag();
        r.flag(); // high_precision_offsets_enabled_flag: inter only
        persistentRiceAdaptation = r.flag();
        if (r.flag()) _unsupported('cabac_bypass_alignment_enabled_flag');
      }
      if (scc) _unsupported('screen content coding extension');
    }
  }

  late final int id;
  late final int chromaFormatIdc;
  late final int width;
  late final int height;
  int confLeft = 0;
  int confRight = 0;
  int confTop = 0;
  int confBottom = 0;
  late final int bitDepthY;
  late final int bitDepthC;
  late final int log2MaxPocLsb;
  late final int log2MinCbSize;
  late final int log2CtbSize;
  late final int log2MinTbSize;
  late final int log2MaxTbSize;
  late final int maxTransformHierarchyDepthIntra;
  late final bool scalingListEnabled;
  HevcScalingList? scalingList;
  late final bool saoEnabled;
  late final bool pcmEnabled;
  int pcmBitDepthY = 8;
  int pcmBitDepthC = 8;
  int log2MinPcmCbSize = 0;
  int log2MaxPcmCbSize = 0;
  bool pcmLoopFilterDisabled = false;
  late final int numShortTermRefPicSets;
  final List<int> numDeltaPocs = [];
  late final bool longTermRefPicsPresent;
  int numLongTermRefPicsSps = 0;
  late final bool temporalMvpEnabled;
  late final bool strongIntraSmoothing;
  bool transformSkipRotation = false;
  bool transformSkipContext = false;
  bool implicitRdpcm = false;
  bool intraSmoothingDisabled = false;
  bool persistentRiceAdaptation = false;
  YuvColorInfo colorInfo = const YuvColorInfo();

  int get subWidthC => chromaFormatIdc == 1 || chromaFormatIdc == 2 ? 2 : 1;
  int get subHeightC => chromaFormatIdc == 1 ? 2 : 1;
  int get ctbSize => 1 << log2CtbSize;
  int get widthInCtbs => (width + ctbSize - 1) >> log2CtbSize;
  int get heightInCtbs => (height + ctbSize - 1) >> log2CtbSize;

  void _parseVui(HevcBitReader r, int maxSubLayersMinus1) {
    if (r.flag() && r.bits(8) == 255) r.skip(32);
    if (r.flag()) r.skip(1);
    int? primaries;
    int? transfer;
    int? matrix;
    bool? fullRange;
    if (r.flag()) {
      r.skip(3);
      fullRange = r.flag();
      if (r.flag()) {
        primaries = r.bits(8);
        transfer = r.bits(8);
        matrix = r.bits(8);
      }
    }
    colorInfo = YuvColorInfo(
      colourPrimaries: primaries,
      transferCharacteristics: transfer,
      matrixCoefficients: matrix,
      fullRange: fullRange,
    );
    if (r.flag()) {
      r
        ..ue()
        ..ue();
    }
    r.skip(3);
    if (r.flag()) {
      for (var i = 0; i < 4; i++) {
        r.ue();
      }
    }
    if (r.flag()) {
      r.skip(64);
      if (r.flag()) r.ue();
      if (r.flag()) _hrd(r, maxSubLayersMinus1);
    }
    if (r.flag()) {
      r.skip(3);
      for (var i = 0; i < 5; i++) {
        r.ue();
      }
    }
  }

  static void _hrd(HevcBitReader r, int maxSubLayersMinus1) {
    final nal = r.flag();
    final vcl = r.flag();
    var subPic = false;
    if (nal || vcl) {
      subPic = r.flag();
      if (subPic) r.skip(19);
      r.skip(8);
      if (subPic) r.skip(4);
      r.skip(15);
    }
    for (var i = 0; i <= maxSubLayersMinus1; i++) {
      var fixedWithinCvs = true;
      if (!r.flag()) fixedWithinCvs = r.flag();
      var lowDelay = false;
      if (fixedWithinCvs) {
        r.ue();
      } else {
        lowDelay = r.flag();
      }
      var cpbCnt = 1;
      if (!lowDelay) cpbCnt = r.ue() + 1;
      for (var k = 0; k < (nal ? 1 : 0) + (vcl ? 1 : 0); k++) {
        for (var j = 0; j < cpbCnt; j++) {
          r
            ..ue()
            ..ue();
          if (subPic) {
            r
              ..ue()
              ..ue();
          }
          r.skip(1);
        }
      }
    }
  }
}

/// Picture parameter set (7.3.2.3).
@internal
final class HevcPps {
  HevcPps.parse(Uint8List rbsp) {
    final r = HevcBitReader(rbsp);
    id = r.ue();
    if (id > 63) throw const FormatException('HEVC: invalid PPS id');
    spsId = r.ue();
    dependentSliceSegmentsEnabled = r.flag();
    outputFlagPresent = r.flag();
    numExtraSliceHeaderBits = r.bits(3);
    signDataHiding = r.flag();
    r.flag(); // cabac_init_present_flag
    r
      ..ue()
      ..ue();
    initQp = 26 + r.se();
    r.flag(); // constrained_intra_pred_flag: no effect for intra pictures
    transformSkipEnabled = r.flag();
    cuQpDeltaEnabled = r.flag();
    if (cuQpDeltaEnabled) diffCuQpDeltaDepth = r.ue();
    cbQpOffset = r.se();
    crQpOffset = r.se();
    sliceChromaQpOffsetsPresent = r.flag();
    r.skip(2); // weighted prediction
    transquantBypassEnabled = r.flag();
    tilesEnabled = r.flag();
    entropyCodingSync = r.flag();
    if (tilesEnabled) {
      numTileColumns = r.ue() + 1;
      numTileRows = r.ue() + 1;
      uniformSpacing = r.flag();
      if (!uniformSpacing) {
        for (var i = 0; i < numTileColumns - 1; i++) {
          columnWidths.add(r.ue() + 1);
        }
        for (var i = 0; i < numTileRows - 1; i++) {
          rowHeights.add(r.ue() + 1);
        }
      }
      loopFilterAcrossTiles = r.flag();
    }
    loopFilterAcrossSlices = r.flag();
    if (r.flag()) {
      deblockingOverrideEnabled = r.flag();
      deblockingDisabled = r.flag();
      if (!deblockingDisabled) {
        betaOffsetDiv2 = r.se();
        tcOffsetDiv2 = r.se();
      }
    }
    if (r.flag()) scalingList = HevcScalingList.parse(r);
    r.flag(); // lists_modification_present_flag
    r.ue(); // log2_parallel_merge_level_minus2
    sliceHeaderExtensionPresent = r.flag();
    if (r.flag()) {
      final range = r.flag();
      r.skip(2);
      final scc = r.flag();
      r.skip(4);
      if (range) {
        if (transformSkipEnabled) log2MaxTransformSkipSize = r.ue() + 2;
        crossComponentPrediction = r.flag();
        chromaQpOffsetListEnabled = r.flag();
        if (chromaQpOffsetListEnabled) {
          diffCuChromaQpOffsetDepth = r.ue();
          final len = r.ue() + 1;
          if (len > 6) {
            throw const FormatException('HEVC: invalid chroma QP offset list');
          }
          for (var i = 0; i < len; i++) {
            cbQpOffsetList.add(r.se());
            crQpOffsetList.add(r.se());
          }
        }
        log2SaoOffsetScaleLuma = r.ue();
        log2SaoOffsetScaleChroma = r.ue();
      }
      if (scc) _unsupported('screen content coding extension');
    }
  }

  late final int id;
  late final int spsId;
  late final bool dependentSliceSegmentsEnabled;
  late final bool outputFlagPresent;
  late final int numExtraSliceHeaderBits;
  late final bool signDataHiding;
  late final int initQp;
  late final bool transformSkipEnabled;
  late final bool cuQpDeltaEnabled;
  int diffCuQpDeltaDepth = 0;
  late final int cbQpOffset;
  late final int crQpOffset;
  late final bool sliceChromaQpOffsetsPresent;
  late final bool transquantBypassEnabled;
  late final bool tilesEnabled;
  late final bool entropyCodingSync;
  int numTileColumns = 1;
  int numTileRows = 1;
  bool uniformSpacing = true;
  final List<int> columnWidths = [];
  final List<int> rowHeights = [];
  bool loopFilterAcrossTiles = true;
  late final bool loopFilterAcrossSlices;
  bool deblockingOverrideEnabled = false;
  bool deblockingDisabled = false;
  int betaOffsetDiv2 = 0;
  int tcOffsetDiv2 = 0;
  HevcScalingList? scalingList;
  late final bool sliceHeaderExtensionPresent;
  int log2MaxTransformSkipSize = 2;
  bool crossComponentPrediction = false;
  bool chromaQpOffsetListEnabled = false;
  int diffCuChromaQpOffsetDepth = 0;
  final List<int> cbQpOffsetList = [];
  final List<int> crQpOffsetList = [];
  int log2SaoOffsetScaleLuma = 0;
  int log2SaoOffsetScaleChroma = 0;
}
