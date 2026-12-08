// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/hevc_bitstream.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/hevc_cabac.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/hevc_intra.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/hevc_loop_filter.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/hevc_parameter_sets.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/hevc_transform.dart';

/// Slice segment header fields used by the decoder (7.3.6.1).
@internal
final class HevcSliceHeader {
  HevcSliceHeader();

  bool dependent = false;
  int segmentAddress = 0;
  bool saoLuma = false;
  bool saoChroma = false;
  int qpY = 26;
  int cbQpOffset = 0;
  int crQpOffset = 0;
  bool cuChromaQpOffsetEnabled = false;
  bool deblockingDisabled = false;
  int betaOffsetDiv2 = 0;
  int tcOffsetDiv2 = 0;
  bool loopFilterAcrossSlices = false;

  /// Bit offset of slice_segment_data() in the RBSP.
  int dataPos = 0;

  HevcSliceHeader copyForDependent() => HevcSliceHeader()
    ..dependent = true
    ..saoLuma = saoLuma
    ..saoChroma = saoChroma
    ..qpY = qpY
    ..cbQpOffset = cbQpOffset
    ..crQpOffset = crQpOffset
    ..cuChromaQpOffsetEnabled = cuChromaQpOffsetEnabled
    ..deblockingDisabled = deblockingDisabled
    ..betaOffsetDiv2 = betaOffsetDiv2
    ..tcOffsetDiv2 = tcOffsetDiv2
    ..loopFilterAcrossSlices = loopFilterAcrossSlices;
}

const _ctxIdxMap = [0, 1, 4, 5, 2, 3, 4, 5, 6, 6, 8, 8, 7, 7, 8, 8];
const _levelScale = [40, 45, 51, 57, 64, 72];
const _chromaMode422 = [
  0, 1, 2, 2, 2, 2, 3, 5, 7, 8, 10, 12, 13, 15, 17, 18, 19, 20, 21, 22, //
  23, 23, 24, 24, 25, 25, 26, 27, 27, 28, 28, 29, 29, 30, 31,
];

/// QpC as a function of qPi for ChromaArrayType 1 (Table 8-10).
@internal
int hevcChromaQp(int qPi, int chromaArrayType) {
  if (chromaArrayType != 1) return qPi < 51 ? qPi : 51;
  if (qPi < 30) return qPi;
  if (qPi > 43) return qPi - 6;
  return const [29, 30, 31, 32, 33, 33, 34, 34, 35, 35, 36, 36, 37, 37][qPi -
      30];
}

/// Decodes the coded slice segments of one intra picture.
@internal
final class HevcPictureDecoder {
  HevcPictureDecoder(this.sps, this.pps) {
    cat = sps.chromaFormatIdc;
    sw = sps.subWidthC;
    sh = sps.subHeightC;
    width = sps.width;
    height = sps.height;
    ctbLog2 = sps.log2CtbSize;
    wCtb = sps.widthInCtbs;
    hCtb = sps.heightInCtbs;
    w4 = (width + 3) >> 2;
    h4 = (height + 3) >> 2;
    final cw = cat == 0 ? 0 : width ~/ sw;
    final ch = cat == 0 ? 0 : height ~/ sh;
    planes = [
      Uint16List(width * height),
      Uint16List(cw * ch),
      Uint16List(cw * ch),
    ];
    strides = [width, cw, cw];
    planeHeights = [height, ch, ch];
    final n4 = w4 * h4;
    decoded = Uint8List(n4);
    predModeY = Uint8List(n4);
    ctDepth = Uint8List(n4);
    qpMap = Int8List(n4);
    noFilter = Uint8List(n4);
    edgeV = Uint8List(n4);
    edgeH = Uint8List(n4);
    final nCtb = wCtb * hCtb;
    ctbSliceAddr = Int32List(nCtb)..fillRange(0, nCtb, -1);
    ctbHeader = List.filled(nCtb, null);
    sao = Int16List(nCtb * 3 * 6);
    _buildTiles();
    qpBdOffsetY = 6 * (sps.bitDepthY - 8);
    qpBdOffsetC = 6 * (sps.bitDepthC - 8);
    log2MinCuQpDeltaSize = ctbLog2 - pps.diffCuQpDeltaDepth;
    log2MinCuChromaQpOffsetSize = ctbLog2 - pps.diffCuChromaQpOffsetDepth;
    scaling = sps.scalingListEnabled
        ? (pps.scalingList ?? sps.scalingList)?.factors
        : null;
  }

  final HevcSps sps;
  final HevcPps pps;
  late final int cat;
  late final int sw;
  late final int sh;
  late final int width;
  late final int height;
  late final int ctbLog2;
  late final int wCtb;
  late final int hCtb;
  late final int w4;
  late final int h4;
  late final List<Uint16List> planes;
  late final List<int> strides;
  late final List<int> planeHeights;

  // Per 4x4 luma block state.
  late final Uint8List decoded;
  late final Uint8List predModeY;
  late final Uint8List ctDepth;
  late final Int8List qpMap;
  late final Uint8List noFilter;
  late final Uint8List edgeV;
  late final Uint8List edgeH;

  // Per CTB (raster) state.
  late final Int32List ctbSliceAddr;
  late final List<HevcSliceHeader?> ctbHeader;

  /// Per CTB and component: type, band position / eo class, 4 offsets.
  late final Int16List sao;
  late final Int32List ctbRsToTs;
  late final Int32List ctbTsToRs;
  late final Int32List tileIdTs;
  late final Int32List colBd;
  late final Int32List rowBd;
  late final int qpBdOffsetY;
  late final int qpBdOffsetC;
  late final int log2MinCuQpDeltaSize;
  late final int log2MinCuChromaQpOffsetSize;
  late final List<List<Uint8List>>? scaling;

  int decodedCtbs = 0;

  // Slice state.
  late HevcSliceHeader _sh;
  int _sliceAddrRs = 0;
  late HevcCabac _c;
  Uint8List? _wppStates;
  late Int32List _wppStat;
  Uint8List? _dsStates;
  late Int32List _dsStat;
  int _ctbAddrRs = 0;
  int _ctbAddrTs = 0;

  // QP state.
  bool _resetQpPrev = true;
  bool _qgPending = false;
  int _qgX = 0;
  int _qgY = 0;
  int _lastQpY = 26;
  int _qpPred = 26;
  int _qpY = 26;
  bool _isCuQpDeltaCoded = false;
  int _cuQpDeltaVal = 0;
  bool _isCuChromaQpOffsetCoded = false;
  int _cuQpOffsetCb = 0;
  int _cuQpOffsetCr = 0;

  // CU state.
  bool _bypass = false;
  bool _nxn = false;
  int _cuX = 0;
  int _cuY = 0;
  int _cuLog2 = 0;
  final Int32List _cuChromaMode = Int32List(4);
  final Int32List _cuChromaSyntax = Int32List(4);

  // Scratch.
  final Int32List _coeffs = Int32List(32 * 32);
  final Int32List _lumaRes = Int32List(32 * 32);
  final Int32List _tmp = Int32List(32 * 32);
  final Int32List _left = Int32List(129);
  final Int32List _top = Int32List(129);
  final Int32List _ref = Int32List(3 * 64 + 1);
  final Int32List _refLine = Int32List(4 * 64 + 1);
  final Uint8List _refAvail = Uint8List(4 * 64 + 1);
  final Uint8List _csbf = Uint8List(64);
  final Int32List _sigPos = Int32List(16);
  final Int32List _absLvl = Int32List(16);

  void _buildTiles() {
    final cols = pps.tilesEnabled ? pps.numTileColumns : 1;
    final rows = pps.tilesEnabled ? pps.numTileRows : 1;
    if (cols > wCtb || rows > hCtb) {
      throw const FormatException('HEVC: invalid tile configuration');
    }
    colBd = Int32List(cols + 1);
    rowBd = Int32List(rows + 1);
    for (var i = 0; i < cols; i++) {
      final w = pps.uniformSpacing || !pps.tilesEnabled
          ? ((i + 1) * wCtb) ~/ cols - (i * wCtb) ~/ cols
          : (i < cols - 1 ? pps.columnWidths[i] : wCtb - colBd[i]);
      if (w <= 0 || w > wCtb - colBd[i]) {
        throw const FormatException('HEVC: invalid tile width');
      }
      colBd[i + 1] = colBd[i] + w;
    }
    for (var j = 0; j < rows; j++) {
      final h = pps.uniformSpacing || !pps.tilesEnabled
          ? ((j + 1) * hCtb) ~/ rows - (j * hCtb) ~/ rows
          : (j < rows - 1 ? pps.rowHeights[j] : hCtb - rowBd[j]);
      if (h <= 0 || h > hCtb - rowBd[j]) {
        throw const FormatException('HEVC: invalid tile height');
      }
      rowBd[j + 1] = rowBd[j] + h;
    }
    if (colBd[cols] != wCtb || rowBd[rows] != hCtb) {
      throw const FormatException('HEVC: invalid tile sizes');
    }
    final n = wCtb * hCtb;
    ctbRsToTs = Int32List(n);
    ctbTsToRs = Int32List(n);
    tileIdTs = Int32List(n);
    var ts = 0;
    var tile = 0;
    for (var j = 0; j < rows; j++) {
      for (var i = 0; i < cols; i++, tile++) {
        for (var y = rowBd[j]; y < rowBd[j + 1]; y++) {
          for (var x = colBd[i]; x < colBd[i + 1]; x++) {
            final rs = y * wCtb + x;
            ctbRsToTs[rs] = ts;
            ctbTsToRs[ts] = rs;
            tileIdTs[ts] = tile;
            ts++;
          }
        }
      }
    }
  }

  int _tileOfRs(int rs) => tileIdTs[ctbRsToTs[rs]];

  /// Parses the slice segment header from [r] (positioned after the NAL
  /// header). [prev] is the last independent slice header of the picture.
  HevcSliceHeader parseHeader(
    HevcBitReader r,
    int nalType,
    HevcSliceHeader? prev,
  ) {
    final first = r.flag();
    if (nalType >= 16 && nalType <= 23) r.skip(1);
    final ppsId = r.ue();
    if (ppsId != pps.id) {
      throw const FormatException(
        'HEVC: slices of one picture refer to different PPSs',
      );
    }
    var dependent = false;
    var address = 0;
    if (!first) {
      if (pps.dependentSliceSegmentsEnabled) dependent = r.flag();
      final n = wCtb * hCtb;
      var bits = 0;
      while ((1 << bits) < n) {
        bits++;
      }
      address = r.bits(bits);
      if (address >= n) {
        throw const FormatException('HEVC: invalid slice_segment_address');
      }
    }
    HevcSliceHeader h;
    if (dependent) {
      if (prev == null) {
        throw const FormatException(
          'HEVC: dependent slice segment without a preceding slice',
        );
      }
      h = prev.copyForDependent();
    } else {
      h = HevcSliceHeader();
      r.skip(pps.numExtraSliceHeaderBits);
      final type = r.ue();
      if (type != 2) {
        throw const FormatException(
          'HEVC: P and B slices are not supported (intra pictures only)',
        );
      }
      if (pps.outputFlagPresent) r.skip(1);
      if (nalType != 19 && nalType != 20) {
        r.skip(sps.log2MaxPocLsb);
        if (!r.flag()) {
          hevcParseShortTermRps(
            r,
            sps.numShortTermRefPicSets,
            sps.numShortTermRefPicSets,
            sps.numDeltaPocs,
          );
        } else if (sps.numShortTermRefPicSets > 1) {
          var bits = 0;
          while ((1 << bits) < sps.numShortTermRefPicSets) {
            bits++;
          }
          r.skip(bits);
        }
        if (sps.longTermRefPicsPresent) {
          var numSps = 0;
          if (sps.numLongTermRefPicsSps > 0) numSps = r.ue();
          final numPics = r.ue();
          for (var i = 0; i < numSps + numPics; i++) {
            if (i < numSps) {
              if (sps.numLongTermRefPicsSps > 1) {
                var bits = 0;
                while ((1 << bits) < sps.numLongTermRefPicsSps) {
                  bits++;
                }
                r.skip(bits);
              }
            } else {
              r.skip(sps.log2MaxPocLsb + 1);
            }
            if (r.flag()) r.ue();
          }
        }
        if (sps.temporalMvpEnabled) r.skip(1);
      }
      if (sps.saoEnabled) {
        h.saoLuma = r.flag();
        if (cat != 0) h.saoChroma = r.flag();
      }
      h.qpY = pps.initQp + r.se();
      if (h.qpY < -qpBdOffsetY || h.qpY > 51) {
        throw const FormatException('HEVC: invalid slice QP');
      }
      if (pps.sliceChromaQpOffsetsPresent) {
        h
          ..cbQpOffset = r.se()
          ..crQpOffset = r.se();
      }
      if (pps.chromaQpOffsetListEnabled) h.cuChromaQpOffsetEnabled = r.flag();
      var override = false;
      if (pps.deblockingOverrideEnabled) override = r.flag();
      if (override) {
        h.deblockingDisabled = r.flag();
        if (!h.deblockingDisabled) {
          h
            ..betaOffsetDiv2 = r.se()
            ..tcOffsetDiv2 = r.se();
        }
      } else {
        h
          ..deblockingDisabled = pps.deblockingDisabled
          ..betaOffsetDiv2 = pps.betaOffsetDiv2
          ..tcOffsetDiv2 = pps.tcOffsetDiv2;
      }
      h.loopFilterAcrossSlices = pps.loopFilterAcrossSlices;
      if (pps.loopFilterAcrossSlices &&
          (h.saoLuma || h.saoChroma || !h.deblockingDisabled)) {
        h.loopFilterAcrossSlices = r.flag();
      }
    }
    h
      ..dependent = dependent
      ..segmentAddress = address;
    if (pps.tilesEnabled || pps.entropyCodingSync) {
      final n = r.ue();
      if (n > 0) {
        final len = r.ue() + 1;
        if (len > 32) {
          throw const FormatException('HEVC: invalid offset_len_minus1');
        }
        r.skip(len * n);
      }
    }
    if (pps.sliceHeaderExtensionPresent) r.skip(8 * r.ue());
    if (r.bit() != 1) {
      throw const FormatException('HEVC: invalid slice header alignment');
    }
    r.byteAlign();
    h.dataPos = r.pos;
    return h;
  }

  /// Decodes slice_segment_data() of [h] from [rbsp].
  void decodeSegment(HevcSliceHeader h, Uint8List rbsp) {
    _sh = h;
    _c = HevcCabac(rbsp)..start(h.dataPos);
    if (!h.dependent) {
      _sliceAddrRs = h.segmentAddress;
      _resetQpPrev = true;
      _cuQpOffsetCb = 0;
      _cuQpOffsetCr = 0;
    } else if (ctbSliceAddr[h.segmentAddress] != -1 || h.segmentAddress == 0) {
      throw const FormatException('HEVC: invalid dependent slice segment');
    }
    _ctbAddrRs = h.segmentAddress;
    _ctbAddrTs = ctbRsToTs[_ctbAddrRs];
    if (ctbSliceAddr[_ctbAddrRs] != -1) {
      throw const FormatException('HEVC: overlapping slice segments');
    }
    final total = wCtb * hCtb;
    // Context initialization at the start of the segment (9.3.1).
    final ctbX = _ctbAddrRs % wCtb;
    final tileStart =
        _ctbAddrTs == 0 || tileIdTs[_ctbAddrTs] != tileIdTs[_ctbAddrTs - 1];
    if (tileStart) {
      _c.initContexts(_sh.qpY);
      _resetQpPrev = true;
    } else if (pps.entropyCodingSync && _isTileRowStart(_ctbAddrRs, ctbX)) {
      _wppSync();
      _resetQpPrev = true;
    } else if (h.dependent) {
      final ds = _dsStates;
      if (ds == null) {
        throw const FormatException('HEVC: missing dependent slice state');
      }
      _c.states.setAll(0, ds);
      _c.statCoeff.setAll(0, _dsStat);
    } else {
      _c.initContexts(_sh.qpY);
    }
    for (;;) {
      ctbSliceAddr[_ctbAddrRs] = _sliceAddrRs;
      ctbHeader[_ctbAddrRs] = _sh;
      _codingTreeUnit();
      decodedCtbs++;
      final end = _c.terminate() == 1;
      if (pps.entropyCodingSync &&
          (_ctbAddrRs % wCtb == 1 ||
              (_ctbAddrRs > 1 &&
                  _ctbAddrRs % wCtb >= 2 &&
                  tileIdTs[_ctbAddrTs] != _tileOfRs(_ctbAddrRs - 2)) ||
              (wCtb == 1))) {
        _wppStates = Uint8List.fromList(_c.states);
        _wppStat = Int32List.fromList(_c.statCoeff);
      }
      _ctbAddrTs++;
      if (end) {
        if (pps.dependentSliceSegmentsEnabled) {
          _dsStates = Uint8List.fromList(_c.states);
          _dsStat = Int32List.fromList(_c.statCoeff);
        }
        return;
      }
      if (_ctbAddrTs >= total) {
        throw const FormatException('HEVC: slice data overruns picture');
      }
      _ctbAddrRs = ctbTsToRs[_ctbAddrTs];
      final x = _ctbAddrRs % wCtb;
      final newTile = tileIdTs[_ctbAddrTs] != tileIdTs[_ctbAddrTs - 1];
      final newRow = pps.entropyCodingSync && _isTileRowStart(_ctbAddrRs, x);
      if ((pps.tilesEnabled && newTile) || newRow) {
        if (_c.terminate() != 1) {
          throw const FormatException('HEVC: missing end_of_subset_one_bit');
        }
        _c.start(_c.alignedPos);
        _resetQpPrev = true;
        if (newTile) {
          _c.initContexts(_sh.qpY);
        } else {
          _wppSync();
        }
      }
    }
  }

  bool _isTileRowStart(int rs, int x) =>
      x == 0 || _tileOfRs(rs) != _tileOfRs(rs - 1);

  void _wppSync() {
    final x = _ctbAddrRs % wCtb;
    final y = _ctbAddrRs ~/ wCtb;
    var ok = false;
    if (y > 0 && x + 1 < wCtb) {
      final tr = _ctbAddrRs - wCtb + 1;
      ok =
          ctbSliceAddr[tr] == _sliceAddrRs &&
          _tileOfRs(tr) == _tileOfRs(_ctbAddrRs) &&
          _wppStates != null;
    }
    if (ok) {
      _c.states.setAll(0, _wppStates!);
      _c.statCoeff.setAll(0, _wppStat);
    } else {
      _c.initContexts(_sh.qpY);
    }
  }

  // ---------------------------------------------------------------- CTU

  void _codingTreeUnit() {
    final rx = _ctbAddrRs % wCtb;
    final ry = _ctbAddrRs ~/ wCtb;
    if (_sh.saoLuma || _sh.saoChroma) _parseSao(rx, ry);
    _codingQuadtree(rx << ctbLog2, ry << ctbLog2, ctbLog2, 0);
  }

  void _parseSao(int rx, int ry) {
    final base = _ctbAddrRs * 18;
    if (rx > 0) {
      final inSlice = _ctbAddrRs > _sliceAddrRs; // left CTB in slice
      final inTile = _tileOfRs(_ctbAddrRs) == _tileOfRs(_ctbAddrRs - 1);
      if (inSlice && inTile && _c.decode(HevcCtx.saoMerge) == 1) {
        sao.setRange(base, base + 18, sao, base - 18);
        return;
      }
    }
    if (ry > 0) {
      final up = _ctbAddrRs - wCtb;
      final inSlice = up >= _sliceAddrRs;
      final inTile = _tileOfRs(_ctbAddrRs) == _tileOfRs(up);
      if (inSlice && inTile && _c.decode(HevcCtx.saoMerge) == 1) {
        sao.setRange(base, base + 18, sao, up * 18);
        return;
      }
    }
    for (var cIdx = 0; cIdx < (cat != 0 ? 3 : 1); cIdx++) {
      final o = base + cIdx * 6;
      if (!(cIdx == 0 ? _sh.saoLuma : _sh.saoChroma)) {
        sao[o] = 0;
        continue;
      }
      int type;
      if (cIdx == 2) {
        type = sao[o - 6];
      } else if (_c.decode(HevcCtx.saoType) == 0) {
        type = 0;
      } else {
        type = _c.bypass() == 0 ? 1 : 2;
      }
      sao[o] = type;
      if (type == 0) continue;
      final bd = cIdx == 0 ? sps.bitDepthY : sps.bitDepthC;
      final cMax = (1 << ((bd < 10 ? bd : 10) - 5)) - 1;
      final scale = cIdx == 0
          ? pps.log2SaoOffsetScaleLuma
          : pps.log2SaoOffsetScaleChroma;
      final abs = List.filled(4, 0);
      for (var i = 0; i < 4; i++) {
        var v = 0;
        while (v < cMax && _c.bypass() == 1) {
          v++;
        }
        abs[i] = v;
      }
      if (type == 1) {
        for (var i = 0; i < 4; i++) {
          if (abs[i] != 0 && _c.bypass() == 1) abs[i] = -abs[i];
        }
        sao[o + 1] = _c.bypassBits(5);
      } else {
        abs[2] = -abs[2];
        abs[3] = -abs[3];
        if (cIdx == 0) sao[o + 1] = _c.bypassBits(2);
        if (cIdx == 1) sao[o + 1] = _c.bypassBits(2);
        if (cIdx == 2) sao[o + 1] = sao[o - 5];
      }
      for (var i = 0; i < 4; i++) {
        sao[o + 2 + i] = abs[i] * (1 << scale);
      }
    }
  }

  bool _availableNb(int xN, int yN) {
    if (xN < 0 || yN < 0 || xN >= width || yN >= height) return false;
    if (decoded[(yN >> 2) * w4 + (xN >> 2)] == 0) return false;
    final ctb = (yN >> ctbLog2) * wCtb + (xN >> ctbLog2);
    return ctbSliceAddr[ctb] == _sliceAddrRs &&
        _tileOfRs(ctb) == _tileOfRs(_ctbAddrRs);
  }

  void _fill4(Uint8List map, int x0, int y0, int size, int v) {
    final n = size >> 2;
    final bx = x0 >> 2;
    for (var j = 0; j < n; j++) {
      final y = (y0 >> 2) + j;
      if (y >= h4) break;
      final row = y * w4;
      final end = bx + n > w4 ? w4 : bx + n;
      map.fillRange(row + bx, row + end, v);
    }
  }

  void _codingQuadtree(int x0, int y0, int log2, int depth) {
    final size = 1 << log2;
    bool split;
    if (x0 + size <= width && y0 + size <= height && log2 > sps.log2MinCbSize) {
      var ctx = 0;
      if (_availableNb(x0 - 1, y0) &&
          ctDepth[(y0 >> 2) * w4 + ((x0 - 1) >> 2)] > depth) {
        ctx++;
      }
      if (_availableNb(x0, y0 - 1) &&
          ctDepth[((y0 - 1) >> 2) * w4 + (x0 >> 2)] > depth) {
        ctx++;
      }
      split = _c.decode(HevcCtx.splitCu + ctx) == 1;
    } else {
      split = log2 > sps.log2MinCbSize;
    }
    if (log2 >= log2MinCuQpDeltaSize) {
      _isCuQpDeltaCoded = false;
      _cuQpDeltaVal = 0;
      _startQg(x0, y0);
    }
    if (_sh.cuChromaQpOffsetEnabled && log2 >= log2MinCuChromaQpOffsetSize) {
      _isCuChromaQpOffsetCoded = false;
    }
    if (split) {
      final half = size >> 1;
      _codingQuadtree(x0, y0, log2 - 1, depth + 1);
      if (x0 + half < width) {
        _codingQuadtree(x0 + half, y0, log2 - 1, depth + 1);
      }
      if (y0 + half < height) {
        _codingQuadtree(x0, y0 + half, log2 - 1, depth + 1);
      }
      if (x0 + half < width && y0 + half < height) {
        _codingQuadtree(x0 + half, y0 + half, log2 - 1, depth + 1);
      }
    } else {
      _codingUnit(x0, y0, log2, depth);
    }
  }

  void _startQg(int x, int y) {
    _qgX = x;
    _qgY = y;
    _qgPending = true;
  }

  void _predictQp() {
    _qgPending = false;
    final x = _qgX;
    final y = _qgY;
    final prev = _resetQpPrev ? _sh.qpY : _lastQpY;
    _resetQpPrev = false;
    final mask = ~((1 << ctbLog2) - 1);
    var qpA = prev;
    var qpB = prev;
    if (x > 0 && ((x - 1) & mask) == (x & mask)) {
      qpA = qpMap[(y >> 2) * w4 + ((x - 1) >> 2)];
    }
    if (y > 0 && ((y - 1) & mask) == (y & mask)) {
      qpB = qpMap[((y - 1) >> 2) * w4 + (x >> 2)];
    }
    _qpPred = (qpA + qpB + 1) >> 1;
  }

  void _updateQpY() {
    _qpY =
        ((_qpPred + _cuQpDeltaVal + 52 + 2 * qpBdOffsetY) %
            (52 + qpBdOffsetY)) -
        qpBdOffsetY;
  }

  int _candMode(int xN, int yN, int yPb) {
    final inCu =
        xN >= _cuX &&
        yN >= _cuY &&
        xN < _cuX + (1 << _cuLog2) &&
        yN < _cuY + (1 << _cuLog2);
    if (!inCu && !_availableNb(xN, yN)) return 1;
    if (yN < yPb && yN < ((yPb >> ctbLog2) << ctbLog2)) return 1;
    return predModeY[(yN >> 2) * w4 + (xN >> 2)];
  }

  void _codingUnit(int x0, int y0, int log2, int depth) {
    final size = 1 << log2;
    _cuX = x0;
    _cuY = y0;
    _cuLog2 = log2;
    _bypass =
        pps.transquantBypassEnabled && _c.decode(HevcCtx.transquantBypass) == 1;
    _nxn = log2 == sps.log2MinCbSize && _c.decode(HevcCtx.partMode) == 0;
    if (_nxn && log2 - 1 < sps.log2MinTbSize) {
      throw const FormatException('HEVC: invalid NxN partition');
    }
    _fill4(ctDepth, x0, y0, size, depth);
    if (_qgPending) _predictQp();
    _updateQpY();
    var pcm = false;
    if (!_nxn &&
        sps.pcmEnabled &&
        log2 >= sps.log2MinPcmCbSize &&
        log2 <= sps.log2MaxPcmCbSize) {
      pcm = _c.terminate() == 1;
    }
    if (pcm) {
      _fill4(predModeY, x0, y0, size, 1);
      _decodePcm(x0, y0, log2);
      _markTuEdges(x0, y0, size);
    } else {
      final parts = _nxn ? 4 : 1;
      final pb = _nxn ? size >> 1 : size;
      final prev = List.filled(4, false);
      for (var i = 0; i < parts; i++) {
        prev[i] = _c.decode(HevcCtx.prevIntraLuma) == 1;
      }
      for (var i = 0; i < parts; i++) {
        final xPb = x0 + (i & 1) * pb;
        final yPb = y0 + (i >> 1) * pb;
        final a = _candMode(xPb - 1, yPb, yPb);
        final b = _candMode(xPb, yPb - 1, yPb);
        final List<int> cand;
        if (a == b) {
          cand = a < 2
              ? [0, 1, 26]
              : [a, 2 + ((a + 29) % 32), 2 + ((a - 2 + 1) % 32)];
        } else {
          final c = (a != 0 && b != 0) ? 0 : ((a != 1 && b != 1) ? 1 : 26);
          cand = [a, b, c];
        }
        int mode;
        if (prev[i]) {
          var idx = 0;
          if (_c.bypass() == 1) idx = _c.bypass() == 1 ? 2 : 1;
          mode = cand[idx];
        } else {
          mode = _c.bypassBits(5);
          cand.sort();
          for (var k = 0; k < 3; k++) {
            if (mode >= cand[k]) mode++;
          }
        }
        _fill4(predModeY, xPb, yPb, pb, mode);
      }
      final chromaParts = cat == 3 ? parts : (cat != 0 ? 1 : 0);
      for (var i = 0; i < chromaParts; i++) {
        final syn = _c.decode(HevcCtx.intraChroma) == 0 ? 4 : _c.bypassBits(2);
        final xPb = x0 + (i & 1) * pb;
        final yPb = y0 + (i >> 1) * pb;
        final luma = predModeY[(yPb >> 2) * w4 + (xPb >> 2)];
        var mode = syn == 4 ? luma : const [0, 26, 10, 1][syn];
        if (syn < 4 && mode == luma) mode = 34;
        if (cat == 2) mode = _chromaMode422[mode];
        _cuChromaSyntax[i] = syn;
        _cuChromaMode[i] = mode;
      }
      _transformTree(x0, y0, x0, y0, log2, 0, 0, 0, 0);
    }
    _fill4Int8(qpMap, x0, y0, size, _qpY);
    if (_bypass || (pcm && sps.pcmLoopFilterDisabled)) {
      _fill4(noFilter, x0, y0, size, 1);
    }
    _lastQpY = _qpY;
  }

  void _fill4Int8(Int8List map, int x0, int y0, int size, int v) {
    final n = size >> 2;
    for (var j = 0; j < n; j++) {
      final y = (y0 >> 2) + j;
      if (y >= h4) break;
      final row = y * w4;
      final bx = x0 >> 2;
      final end = bx + n > w4 ? w4 : bx + n;
      map.fillRange(row + bx, row + end, v);
    }
  }

  void _decodePcm(int x0, int y0, int log2) {
    final r = HevcBitReader(_c.data, _c.alignedPos);
    final size = 1 << log2;
    final pl = planes[0];
    final shY = sps.bitDepthY - sps.pcmBitDepthY;
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final v = r.bits(sps.pcmBitDepthY) << shY;
        pl[(y0 + y) * width + x0 + x] = v;
      }
    }
    if (cat != 0) {
      final cwid = size ~/ sw;
      final chei = size ~/ sh;
      final shC = sps.bitDepthC - sps.pcmBitDepthC;
      for (var c = 1; c < 3; c++) {
        final p = planes[c];
        final st = strides[c];
        for (var y = 0; y < chei; y++) {
          for (var x = 0; x < cwid; x++) {
            p[(y0 ~/ sh + y) * st + x0 ~/ sw + x] =
                r.bits(sps.pcmBitDepthC) << shC;
          }
        }
      }
    }
    _c.start(r.pos);
    _fill4(decoded, x0, y0, size, 1);
  }

  void _markTuEdges(int x0, int y0, int size) {
    if (_sh.deblockingDisabled) return;
    if ((x0 & 7) == 0 && x0 > 0 && _edgeAllowed(x0 - 1, y0)) {
      for (var y = y0; y < y0 + size && y < height; y += 4) {
        edgeV[(y >> 2) * w4 + (x0 >> 2)] = 1;
      }
    }
    if ((y0 & 7) == 0 && y0 > 0 && _edgeAllowed(x0, y0 - 1)) {
      for (var x = x0; x < x0 + size && x < width; x += 4) {
        edgeH[(y0 >> 2) * w4 + (x >> 2)] = 1;
      }
    }
  }

  bool _edgeAllowed(int xP, int yP) {
    final ctb = (yP >> ctbLog2) * wCtb + (xP >> ctbLog2);
    if (ctb == _ctbAddrRs) return true;
    if (ctbSliceAddr[ctb] != _sliceAddrRs && !_sh.loopFilterAcrossSlices) {
      return false;
    }
    if (!pps.loopFilterAcrossTiles && _tileOfRs(ctb) != _tileOfRs(_ctbAddrRs)) {
      return false;
    }
    return true;
  }

  // ------------------------------------------------------ transform tree

  void _transformTree(
    int x0,
    int y0,
    int xBase,
    int yBase,
    int log2,
    int depth,
    int blkIdx,
    int parentCb,
    int parentCr,
  ) {
    final maxDepth = sps.maxTransformHierarchyDepthIntra + (_nxn ? 1 : 0);
    bool split;
    if (log2 <= sps.log2MaxTbSize &&
        log2 > sps.log2MinTbSize &&
        depth < maxDepth &&
        !(_nxn && depth == 0)) {
      split = _c.decode(HevcCtx.splitTransform + 5 - log2) == 1;
    } else {
      split = log2 > sps.log2MaxTbSize || (_nxn && depth == 0);
    }
    var cbfCb = 0;
    var cbfCr = 0;
    if ((log2 > 2 && cat != 0) || cat == 3) {
      if (depth == 0 || (parentCb & 1) != 0) {
        cbfCb = _c.decode(HevcCtx.cbfChroma + depth);
        if (cat == 2 && (!split || log2 == 3)) {
          cbfCb |= _c.decode(HevcCtx.cbfChroma + depth) << 1;
        }
      }
      if (depth == 0 || (parentCr & 1) != 0) {
        cbfCr = _c.decode(HevcCtx.cbfChroma + depth);
        if (cat == 2 && (!split || log2 == 3)) {
          cbfCr |= _c.decode(HevcCtx.cbfChroma + depth) << 1;
        }
      }
    } else if (cat != 0 && log2 == 2) {
      cbfCb = parentCb;
      cbfCr = parentCr;
    }
    if (split) {
      final half = 1 << (log2 - 1);
      _transformTree(x0, y0, x0, y0, log2 - 1, depth + 1, 0, cbfCb, cbfCr);
      _transformTree(
        x0 + half,
        y0,
        x0,
        y0,
        log2 - 1,
        depth + 1,
        1,
        cbfCb,
        cbfCr, //
      );
      _transformTree(
        x0,
        y0 + half,
        x0,
        y0,
        log2 - 1,
        depth + 1,
        2,
        cbfCb,
        cbfCr, //
      );
      _transformTree(
        x0 + half,
        y0 + half,
        x0,
        y0,
        log2 - 1,
        depth + 1,
        3,
        cbfCb, //
        cbfCr,
      );
    } else {
      final cbfLuma = _c.decode(HevcCtx.cbfLuma + (depth == 0 ? 1 : 0)) == 1;
      _transformUnit(x0, y0, xBase, yBase, log2, blkIdx, cbfLuma, cbfCb, cbfCr);
    }
  }

  int _chromaPart(int x, int y) {
    if (!(_nxn && cat == 3)) return 0;
    final half = 1 << (_cuLog2 - 1);
    return (y - _cuY >= half ? 2 : 0) + (x - _cuX >= half ? 1 : 0);
  }

  void _transformUnit(
    int x0,
    int y0,
    int xBase,
    int yBase,
    int log2,
    int blkIdx,
    bool cbfLuma,
    int cbfCb,
    int cbfCr,
  ) {
    final cbfChroma = cat != 0 && (cbfCb | cbfCr) != 0;
    if (cbfLuma || cbfChroma) {
      if (pps.cuQpDeltaEnabled && !_isCuQpDeltaCoded) {
        var v = 0;
        while (v < 5 && _c.decode(HevcCtx.cuQpDelta + (v == 0 ? 0 : 1)) == 1) {
          v++;
        }
        if (v == 5) {
          var k = 0;
          while (_c.bypass() == 1) {
            v += 1 << k;
            k++;
            if (k > 31) throw const FormatException('HEVC: bad cu_qp_delta');
          }
          v += _c.bypassBits(k);
        }
        if (v > 0 && _c.bypass() == 1) v = -v;
        _isCuQpDeltaCoded = true;
        _cuQpDeltaVal = v;
        _updateQpY();
      }
      if (_sh.cuChromaQpOffsetEnabled &&
          cbfChroma &&
          !_bypass &&
          !_isCuChromaQpOffsetCoded) {
        final flag = _c.decode(HevcCtx.chromaQpOffsetFlag) == 1;
        if (flag) {
          var idx = 0;
          final len = pps.cbQpOffsetList.length;
          while (idx < len - 1 && _c.decode(HevcCtx.chromaQpOffsetIdx) == 1) {
            idx++;
          }
          _cuQpOffsetCb = pps.cbQpOffsetList[idx];
          _cuQpOffsetCr = pps.crQpOffsetList[idx];
        } else {
          _cuQpOffsetCb = 0;
          _cuQpOffsetCr = 0;
        }
        _isCuChromaQpOffsetCoded = true;
      }
    }
    // Luma.
    final lumaMode = predModeY[(y0 >> 2) * w4 + (x0 >> 2)];
    _predict(0, x0, y0, log2, lumaMode);
    if (cbfLuma) {
      _residual(0, log2, lumaMode, _coeffs);
      _addResidual(0, x0, y0, log2, _coeffs);
      if (pps.crossComponentPrediction) {
        _lumaRes.setRange(0, 1 << (2 * log2), _coeffs);
      }
    }
    _fill4(decoded, x0, y0, 1 << log2, 1);
    _markTuEdges(x0, y0, 1 << log2);
    if (cat == 0) return;
    if (log2 > 2 || cat == 3) {
      final log2C = cat == 3 ? log2 : log2 - 1;
      final part = _chromaPart(x0, y0);
      _chroma(x0 ~/ sw, y0 ~/ sh, log2C, part, cbfCb, cbfCr, cbfLuma);
    } else if (blkIdx == 3) {
      _chroma(xBase ~/ sw, yBase ~/ sh, 2, 0, cbfCb, cbfCr, false);
    }
  }

  void _chroma(
    int xc,
    int yc,
    int log2C,
    int part,
    int cbfCb,
    int cbfCr,
    bool cbfLuma,
  ) {
    final mode = _cuChromaMode[part];
    final ccp =
        pps.crossComponentPrediction && cbfLuma && _cuChromaSyntax[part] == 4;
    for (var c = 1; c < 3; c++) {
      var resScale = 0;
      if (ccp) {
        var v = 0;
        while (v < 4 && _c.decode(HevcCtx.resScaleAbs + 4 * (c - 1) + v) == 1) {
          v++;
        }
        if (v > 0) {
          resScale = 1 << (v - 1);
          if (_c.decode(HevcCtx.resScaleSign + c - 1) == 1) {
            resScale = -resScale;
          }
        }
      }
      final cbf = c == 1 ? cbfCb : cbfCr;
      for (var t = 0; t < (cat == 2 ? 2 : 1); t++) {
        final y = yc + (t << log2C);
        _predict(c, xc, y, log2C, mode);
        final n2 = 1 << (2 * log2C);
        if ((cbf >> t) & 1 != 0) {
          _residual(c, log2C, mode, _coeffs);
        } else if (resScale != 0) {
          _coeffs.fillRange(0, n2, 0);
        } else {
          continue;
        }
        if (resScale != 0) {
          final bdY = sps.bitDepthY;
          final bdC = sps.bitDepthC;
          for (var i = 0; i < n2; i++) {
            _coeffs[i] += (resScale * ((_lumaRes[i] << bdC) >> bdY)) >> 3;
          }
        }
        _addResidual(c, xc, y, log2C, _coeffs);
      }
    }
  }

  void _addResidual(int c, int x0, int y0, int log2, Int32List r) {
    final p = planes[c];
    final st = strides[c];
    final n = 1 << log2;
    final maxV = (1 << (c == 0 ? sps.bitDepthY : sps.bitDepthC)) - 1;
    for (var y = 0; y < n; y++) {
      final row = (y0 + y) * st + x0;
      for (var x = 0; x < n; x++) {
        final v = p[row + x] + r[y * n + x];
        p[row + x] = v < 0 ? 0 : (v > maxV ? maxV : v);
      }
    }
  }

  // ----------------------------------------------------------- prediction

  void _predict(int c, int x0, int y0, int log2, int mode) {
    final n = 1 << log2;
    final p = planes[c];
    final st = strides[c];
    final bd = c == 0 ? sps.bitDepthY : sps.bitDepthC;
    final sx = c == 0 ? 1 : sw;
    final sy = c == 0 ? 1 : sh;
    final total = 4 * n + 1;
    final line = _refLine;
    final av = _refAvail;
    var any = false;
    // Order: p[-1][2n-1] .. p[-1][-1], p[0][-1] .. p[2n-1][-1].
    for (var i = 0; i < total; i++) {
      int x;
      int y;
      if (i <= 2 * n) {
        x = x0 - 1;
        y = y0 + 2 * n - 1 - i;
      } else {
        x = x0 + i - 2 * n - 1;
        y = y0 - 1;
      }
      final ok = x >= 0 && y >= 0 && _availableNb(x * sx, y * sy);
      av[i] = ok ? 1 : 0;
      if (ok) {
        line[i] = p[y * st + x];
        any = true;
      }
    }
    if (!any) {
      line.fillRange(0, total, 1 << (bd - 1));
    } else {
      if (av[0] == 0) {
        var k = 1;
        while (av[k] == 0) {
          k++;
        }
        line[0] = line[k];
      }
      for (var i = 1; i < total; i++) {
        if (av[i] == 0) line[i] = line[i - 1];
      }
    }
    final left = _left;
    final top = _top;
    for (var k = 0; k <= 2 * n; k++) {
      left[k] = line[2 * n - k];
    }
    top[0] = left[0];
    for (var k = 1; k <= 2 * n; k++) {
      top[k] = line[2 * n + k];
    }
    final disableBoundary = sps.implicitRdpcm && _bypass;
    hevcIntraPredict(
      p,
      st,
      x0,
      y0,
      log2,
      mode,
      left,
      top,
      _ref,
      smoothing: (c == 0 || cat == 3) && !sps.intraSmoothingDisabled,
      strong: c == 0 && sps.strongIntraSmoothing,
      edgeFilters: c == 0 && n < 32 && !disableBoundary,
      bitDepth: bd,
    );
  }

  // ------------------------------------------------------------ residual

  int _lastPrefix(int base, int log2, int cIdx) {
    final cMax = (log2 << 1) - 1;
    int offset;
    int shift;
    if (cIdx == 0) {
      offset = 3 * (log2 - 2) + ((log2 - 1) >> 2);
      shift = (log2 + 1) >> 2;
    } else {
      offset = 15;
      shift = log2 - 2;
    }
    var v = 0;
    while (v < cMax && _c.decode(base + offset + (v >> shift)) == 1) {
      v++;
    }
    return v;
  }

  int _lastSuffix(int prefix) {
    if (prefix <= 3) return prefix;
    final bits = (prefix >> 1) - 1;
    return (1 << bits) * (2 + (prefix & 1)) + _c.bypassBits(bits);
  }

  int _absRemaining(int rice) {
    var prefix = 0;
    while (prefix < 32 && _c.bypass() == 1) {
      prefix++;
    }
    if (prefix <= 3) return (prefix << rice) + _c.bypassBits(rice);
    return (((1 << (prefix - 3)) + 2) << rice) +
        _c.bypassBits(prefix - 3 + rice);
  }

  /// Parses residual_coding() and reconstructs the residual into [out].
  void _residual(int cIdx, int log2, int predMode, Int32List out) {
    final n = 1 << log2;
    out.fillRange(0, n * n, 0);
    var ts = false;
    if (pps.transformSkipEnabled &&
        !_bypass &&
        log2 <= pps.log2MaxTransformSkipSize) {
      ts = _c.decode(HevcCtx.transformSkip + (cIdx > 0 ? 1 : 0)) == 1;
    }
    final px = _lastPrefix(HevcCtx.lastX, log2, cIdx);
    final py = _lastPrefix(HevcCtx.lastY, log2, cIdx);
    var lastX = _lastSuffix(px);
    var lastY = _lastSuffix(py);
    var scanIdx = 0;
    if (log2 == 2 || (log2 == 3 && (cIdx == 0 || cat == 3))) {
      if (predMode >= 6 && predMode <= 14) {
        scanIdx = 2;
      } else if (predMode >= 22 && predMode <= 30) {
        scanIdx = 1;
      }
    }
    if (scanIdx == 2) {
      final t = lastX;
      lastX = lastY;
      lastY = t;
    }
    if (lastX >= n || lastY >= n) {
      throw const FormatException('HEVC: invalid last significant position');
    }
    final sbLog2 = log2 - 2;
    final sbW = 1 << sbLog2;
    final scanSb = hevcScanOrder(sbLog2, scanIdx);
    final scanPos = hevcScanOrder(2, scanIdx);
    var lastSub = 0;
    for (var i = sbW * sbW - 1; i >= 0; i--) {
      if (scanSb[i * 2] == lastX >> 2 && scanSb[i * 2 + 1] == lastY >> 2) {
        lastSub = i;
        break;
      }
    }
    var lastPos = 0;
    for (var p = 15; p >= 0; p--) {
      if (scanPos[p * 2] == (lastX & 3) && scanPos[p * 2 + 1] == (lastY & 3)) {
        lastPos = p;
        break;
      }
    }
    final csbf = _csbf..fillRange(0, sbW * sbW, 0);
    final tsCtx = sps.transformSkipContext && (ts || _bypass);
    final rdpcm =
        sps.implicitRdpcm &&
        (ts || _bypass) &&
        (predMode == 10 || predMode == 26);
    final signHidingAllowed = pps.signDataHiding && !_bypass && !rdpcm;
    final greater1Base = HevcCtx.greater1 + (cIdx > 0 ? 16 : 0);
    var c1 = 1;
    for (var i = lastSub; i >= 0; i--) {
      final xS = scanSb[i * 2];
      final yS = scanSb[i * 2 + 1];
      final right = xS < sbW - 1 ? csbf[yS * sbW + xS + 1] : 0;
      final below = yS < sbW - 1 ? csbf[(yS + 1) * sbW + xS] : 0;
      var inferDc = false;
      var coded = 1;
      if (i < lastSub && i > 0) {
        final ctx = (right | below) + (cIdx > 0 ? 2 : 0);
        coded = _c.decode(HevcCtx.codedSubBlock + ctx);
        inferDc = true;
      }
      csbf[yS * sbW + xS] = coded;
      var nSig = 0;
      var start = 15;
      if (i == lastSub) {
        _sigPos[nSig++] = lastPos;
        start = lastPos - 1;
      }
      if (coded == 1) {
        final prevCsbf = right | (below << 1);
        for (var p = start; p >= 0; p--) {
          final xC = (xS << 2) + scanPos[p * 2];
          final yC = (yS << 2) + scanPos[p * 2 + 1];
          if (p > 0 || !inferDc) {
            final ctx = _sigCtx(
              xC,
              yC,
              log2,
              cIdx,
              scanIdx,
              prevCsbf,
              xS,
              yS,
              tsCtx, //
            );
            if (_c.decode(HevcCtx.sig + ctx) == 1) {
              _sigPos[nSig++] = p;
              inferDc = false;
            }
          } else {
            _sigPos[nSig++] = p;
          }
        }
      }
      if (nSig == 0) continue;
      var ctxSet = (i == 0 || cIdx > 0) ? 0 : 2;
      if (c1 == 0) ctxSet++;
      c1 = 1;
      var firstG1 = -1;
      final numG1 = nSig < 8 ? nSig : 8;
      for (var k = 0; k < numG1; k++) {
        final g1 = _c.decode(greater1Base + ctxSet * 4 + c1);
        _absLvl[k] = 1 + g1;
        if (g1 == 1) {
          c1 = 0;
          if (firstG1 == -1) firstG1 = k;
        } else if (c1 > 0 && c1 < 3) {
          c1++;
        }
      }
      for (var k = numG1; k < nSig; k++) {
        _absLvl[k] = 1;
      }
      if (firstG1 != -1) {
        _absLvl[firstG1] += _c.decode(
          HevcCtx.greater2 + ctxSet + (cIdx > 0 ? 4 : 0),
        );
      }
      final hidden = signHidingAllowed && _sigPos[0] - _sigPos[nSig - 1] > 3;
      final signCount = hidden ? nSig - 1 : nSig;
      final signs = _c.bypassBits(signCount) << (nSig - signCount);
      var rice = 0;
      var sbType = 0;
      if (sps.persistentRiceAdaptation) {
        sbType = (cIdx == 0 ? 2 : 0) + (ts || _bypass ? 1 : 0);
        rice = _c.statCoeff[sbType] >> 2;
      }
      var firstRem = true;
      var sum = 0;
      for (var k = 0; k < nSig; k++) {
        final base = _absLvl[k];
        final thr = k < 8 ? (k == firstG1 ? 3 : 2) : 1;
        var level = base;
        if (base == thr) {
          final rem = _absRemaining(rice);
          if (sps.persistentRiceAdaptation && firstRem) {
            final s = _c.statCoeff[sbType];
            if (rem >= (3 << (s >> 2))) {
              _c.statCoeff[sbType]++;
            } else if (2 * rem < (1 << (s >> 2)) && s > 0) {
              _c.statCoeff[sbType]--;
            }
          }
          firstRem = false;
          level = base + rem;
          // RExt: no cap at 4 with persistent_rice_adaptation (9.3.3.11).
          if (level > 3 * (1 << rice) &&
              (rice < 4 || sps.persistentRiceAdaptation)) {
            rice++;
          }
        }
        sum += level;
        var neg = (signs >> (nSig - 1 - k)) & 1 == 1;
        if (hidden && k == nSig - 1) neg = sum.isOdd;
        final p = _sigPos[k];
        final xC = (xS << 2) + scanPos[p * 2];
        final yC = (yS << 2) + scanPos[p * 2 + 1];
        out[yC * n + xC] = neg ? -level : level;
      }
    }
    _reconstructResidual(cIdx, log2, predMode, ts, rdpcm, out);
  }

  int _sigCtx(
    int xC,
    int yC,
    int log2,
    int cIdx,
    int scanIdx,
    int prevCsbf,
    int xS,
    int yS,
    bool tsCtx,
  ) {
    int sig;
    if (tsCtx) {
      sig = cIdx == 0 ? 42 : 16;
    } else if (log2 == 2) {
      sig = _ctxIdxMap[(yC << 2) + xC];
    } else if (xC + yC == 0) {
      sig = 0;
    } else {
      final xP = xC & 3;
      final yP = yC & 3;
      switch (prevCsbf) {
        case 0:
          sig = xP + yP == 0 ? 2 : (xP + yP < 3 ? 1 : 0);
        case 1:
          sig = yP == 0 ? 2 : (yP == 1 ? 1 : 0);
        case 2:
          sig = xP == 0 ? 2 : (xP == 1 ? 1 : 0);
        default:
          sig = 2;
      }
      if (cIdx == 0) {
        if (xS > 0 || yS > 0) sig += 3;
        sig += log2 == 3 ? (scanIdx == 0 ? 9 : 15) : 21;
      } else {
        sig += log2 == 3 ? 9 : 12;
      }
    }
    return cIdx == 0 ? sig : 27 + sig;
  }

  void _reconstructResidual(
    int cIdx,
    int log2,
    int predMode,
    bool ts,
    bool rdpcm,
    Int32List r,
  ) {
    final n = 1 << log2;
    final nn = n * n;
    final rotate = sps.transformSkipRotation && n == 4 && (ts || _bypass);
    if (rotate) {
      for (var i = 0; i < nn ~/ 2; i++) {
        final t = r[i];
        r[i] = r[nn - 1 - i];
        r[nn - 1 - i] = t;
      }
    }
    if (!_bypass) {
      final bd = cIdx == 0 ? sps.bitDepthY : sps.bitDepthC;
      int qp;
      if (cIdx == 0) {
        qp = _qpY + qpBdOffsetY;
      } else {
        final off = cIdx == 1
            ? pps.cbQpOffset + _sh.cbQpOffset + _cuQpOffsetCb
            : pps.crQpOffset + _sh.crQpOffset + _cuQpOffsetCr;
        var qPi = _qpY + off;
        if (qPi < -qpBdOffsetC) qPi = -qpBdOffsetC;
        if (qPi > 57) qPi = 57;
        qp = hevcChromaQp(qPi, cat) + qpBdOffsetC;
      }
      final bdShift = bd + log2 - 5;
      final rnd = 1 << (bdShift - 1);
      final scale = _levelScale[qp % 6] << (qp ~/ 6);
      final factors = scaling == null || (ts && n > 4)
          ? null
          : scaling![log2 - 2][cIdx];
      for (var i = 0; i < nn; i++) {
        final v = r[i];
        if (v == 0) continue;
        // Scaling uses the pre-rotation coefficient position (8.6.3 runs
        // before the 8.6.4.2 rotation).
        final m = factors == null ? 16 : factors[rotate ? nn - 1 - i : i];
        final d = (v * m * scale + rnd) >> bdShift;
        r[i] = d < -32768 ? -32768 : (d > 32767 ? 32767 : d);
      }
      final shift2 = 20 - bd;
      if (ts) {
        final tsShift = 5 + log2;
        final rnd2 = 1 << (shift2 - 1);
        for (var i = 0; i < nn; i++) {
          r[i] = ((r[i] << tsShift) + rnd2) >> shift2;
        }
      } else {
        hevcInverseTransform(
          r,
          log2,
          shift2,
          _tmp,
          dst: cIdx == 0 && log2 == 2,
        );
      }
    }
    if (rdpcm) {
      if (predMode == 10) {
        for (var y = 0; y < n; y++) {
          for (var x = 1; x < n; x++) {
            r[y * n + x] += r[y * n + x - 1];
          }
        }
      } else {
        for (var y = 1; y < n; y++) {
          for (var x = 0; x < n; x++) {
            r[y * n + x] += r[(y - 1) * n + x];
          }
        }
      }
    }
  }

  // --------------------------------------------------------- loop filters

  void applyLoopFilters() {
    HevcLoopFilter(this).run();
  }
}
