// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_cdfs.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_headers.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_symbol.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_tables.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_transform.dart';

// Prediction modes.
const _dcPred = 0;
const _vPred = 1;
const _d67Pred = 8;
const _smoothPred = 9;
const _smoothVPred = 10;
const _smoothHPred = 11;
const _uvCflPred = 13;

// Transform types.
const _dctDct = 0;
const _idtx = 9;
const _vDct = 10;
const _hDct = 11;
const _vAdst = 12;
const _hAdst = 13;
const _vFlipadst = 14;
const _hFlipadst = 15;

// Block sizes.
const _block4x4 = 0;
const _block8x8 = 3;
const _block64x64 = 12;
const _block128x128 = 15;

// Transform sizes.
const _tx4x4 = 0;
const _tx32x32 = 3;
const _tx64x64 = 4;
const _tx16x32 = 9;
const _tx32x16 = 10;
const _tx16x64 = 17;
const _tx64x16 = 18;

int _blockWidth(int bs) => kNum4x4BlocksWide[bs] * 4;
int _blockHeight(int bs) => kNum4x4BlocksHigh[bs] * 4;

Uint8List? _qmCache;
Uint8List get _quantizerMatrix =>
    _qmCache ??= base64.decode(kQuantizerMatrixBase64);

/// Decodes the tiles of one intra frame into padded sample planes and runs
/// the deblocking filter (spec 5.11, 7.11 - 7.14).
@internal
final class Av1FrameDecoder {
  Av1FrameDecoder(this.seq, this.fh)
    : bitDepth = seq.bitDepth,
      subX = seq.subX,
      subY = seq.subY,
      numPlanes = seq.numPlanes,
      miRows = fh.miRows,
      miCols = fh.miCols {
    const align = 128;
    final lumaW = (miCols * 4 + align - 1) & ~(align - 1);
    final lumaH = (miRows * 4 + align - 1) & ~(align - 1);
    for (var p = 0; p < numPlanes; p++) {
      final sx = p == 0 ? 0 : subX;
      final sy = p == 0 ? 0 : subY;
      final w = (lumaW >> sx) + 8;
      final h = (lumaH >> sy) + 8;
      planeStride.add(w);
      planes.add(Uint16List(w * h));
      final lw = (miCols + sx) >> sx;
      final lh = (miRows + sy) >> sy;
      lfTxSizes.add(Uint8List(lw * lh));
      lfTxStride.add(lw);
    }
    final n = miRows * miCols;
    miSizes = Uint8List(n);
    yModes = Uint8List(n);
    uvModes = Uint8List(n);
    isInters = Uint8List(n);
    skips = Uint8List(n);
    segmentIds = Uint8List(n);
    interTxSizes = Uint8List(n);
    txTypes = Uint8List(n);
    written = Uint8List(n);
    paletteSizes = [Uint8List(n), Uint8List(n)];
    paletteColors = [Uint16List(n * 8), Uint16List(n * 8)];
    deltaLfs = Int8List(n * 4);
    mvs = Int32List(n * 2);
    cdefStride = (miCols + 15) >> 4;
    cdefIdx = Int8List(cdefStride * ((miRows + 15) >> 4))
      ..fillRange(0, cdefStride * ((miRows + 15) >> 4), -1);
    for (var p = 0; p < numPlanes; p++) {
      final sx = p == 0 ? 0 : subX;
      final sy = p == 0 ? 0 : subY;
      final unitSize = fh.loopRestorationSize[p];
      final rows = _countUnits(unitSize, _round2(fh.frameHeight, sy));
      final cols = _countUnits(unitSize, _round2(fh.upscaledWidth, sx));
      lrUnitRows.add(rows);
      lrUnitCols.add(cols);
      lrType.add(Uint8List(rows * cols));
      lrWiener.add(Int8List(rows * cols * 6));
      lrSgrSet.add(Uint8List(rows * cols));
      lrSgrXqd.add(Int16List(rows * cols * 2));
    }
    final aboveLen = miCols + 32;
    for (var p = 0; p < 3; p++) {
      aboveLevelCtx.add(Uint8List(aboveLen));
      aboveDcCtx.add(Uint8List(aboveLen));
      leftLevelCtx.add(Uint8List(miRows + 32));
      leftDcCtx.add(Uint8List(miRows + 32));
      blockDecoded.add(Uint8List(_bdStride * _bdStride));
    }
  }

  final Av1SequenceHeader seq;
  final Av1FrameHeader fh;
  final int bitDepth;
  final int subX;
  final int subY;
  final int numPlanes;
  final int miRows;
  final int miCols;

  final List<Uint16List> planes = [];
  final List<int> planeStride = [];
  final List<Uint8List> lfTxSizes = [];
  final List<int> lfTxStride = [];

  late final Uint8List miSizes;
  late final Uint8List yModes;
  late final Uint8List uvModes;
  late final Uint8List isInters;
  late final Uint8List skips;
  late final Uint8List segmentIds;
  late final Uint8List interTxSizes;
  late final Uint8List txTypes;
  late final Uint8List written;
  late final List<Uint8List> paletteSizes;
  late final List<Uint16List> paletteColors;
  late final Int8List deltaLfs;
  late final Int32List mvs;
  late final int cdefStride;
  late final Int8List cdefIdx;

  final List<int> lrUnitRows = [];
  final List<int> lrUnitCols = [];
  final List<Uint8List> lrType = [];
  final List<Int8List> lrWiener = [];
  final List<Uint8List> lrSgrSet = [];
  final List<Int16List> lrSgrXqd = [];

  static int _round2(int x, int n) => n == 0 ? x : (x + (1 << (n - 1))) >> n;
  static int _countUnits(int unitSize, int frameSize) {
    final v = (frameSize + (unitSize >> 1)) ~/ unitSize;
    return v > 1 ? v : 1;
  }

  // ---------------------------------------------------------------------
  // Tile state.

  late Av1SymbolDecoder _sd;
  late Av1Cdfs _cdf;
  int _miRowStart = 0;
  int _miRowEnd = 0;
  int _miColStart = 0;
  int _miColEnd = 0;
  int _currentQIndex = 0;
  bool _readDeltas = false;
  final List<int> _deltaLf = [0, 0, 0, 0];
  final List<Uint8List> aboveLevelCtx = [];
  final List<Uint8List> aboveDcCtx = [];
  final List<Uint8List> leftLevelCtx = [];
  final List<Uint8List> leftDcCtx = [];
  final List<List<int>> _refSgrXqd = [
    [-32, 31],
    [-32, 31],
    [-32, 31],
  ];
  final List<List<int>> _refLrWiener = List.generate(
    3,
    (_) => List.filled(6, 0),
  );

  // BlockDecoded[plane][y][x] for y, x in -1..32, offset by 1.
  static const _bdStride = 35;
  final List<Uint8List> blockDecoded = [];

  /// Decodes one tile whose symbol data is [data][start, start + size).
  void decodeTile(
    Uint8List data,
    int start,
    int size,
    int tileRow,
    int tileCol,
  ) {
    _miRowStart = fh.miRowStarts[tileRow];
    _miRowEnd = fh.miRowStarts[tileRow + 1];
    _miColStart = fh.miColStarts[tileCol];
    _miColEnd = fh.miColStarts[tileCol + 1];
    _currentQIndex = fh.baseQIdx;
    _sd = Av1SymbolDecoder(data, start, size, adapt: !fh.disableCdfUpdate);
    _cdf = Av1Cdfs(fh.baseQIdx);
    // clear_above_context()
    for (var p = 0; p < 3; p++) {
      aboveLevelCtx[p].fillRange(0, aboveLevelCtx[p].length, 0);
      aboveDcCtx[p].fillRange(0, aboveDcCtx[p].length, 0);
    }
    for (var i = 0; i < 4; i++) {
      _deltaLf[i] = 0;
    }
    for (var p = 0; p < numPlanes; p++) {
      _refSgrXqd[p][0] = -32;
      _refSgrXqd[p][1] = 31;
      for (var pass = 0; pass < 2; pass++) {
        _refLrWiener[p][pass * 3 + 0] = 3;
        _refLrWiener[p][pass * 3 + 1] = -7;
        _refLrWiener[p][pass * 3 + 2] = 15;
      }
    }
    final sbSize = seq.use128 ? _block128x128 : _block64x64;
    final sbSize4 = kNum4x4BlocksWide[sbSize];
    for (var r = _miRowStart; r < _miRowEnd; r += sbSize4) {
      // clear_left_context()
      for (var p = 0; p < 3; p++) {
        leftLevelCtx[p].fillRange(0, leftLevelCtx[p].length, 0);
        leftDcCtx[p].fillRange(0, leftDcCtx[p].length, 0);
      }
      for (var c = _miColStart; c < _miColEnd; c += sbSize4) {
        _readDeltas = fh.deltaQPresent;
        _clearCdef(r, c);
        _clearBlockDecodedFlags(r, c, sbSize4);
        _readLr(r, c, sbSize);
        _decodePartition(r, c, sbSize);
      }
    }
  }

  void _clearCdef(int r, int c) {
    _setCdef(r, c, -1);
    if (seq.use128) {
      _setCdef(r, c + 16, -1);
      _setCdef(r + 16, c, -1);
      _setCdef(r + 16, c + 16, -1);
    }
  }

  void _setCdef(int r, int c, int v) {
    if (r >= miRows || c >= miCols) return;
    cdefIdx[(r >> 4) * cdefStride + (c >> 4)] = v;
  }

  void _clearBlockDecodedFlags(int r, int c, int sbSize4) {
    for (var plane = 0; plane < numPlanes; plane++) {
      final sx = plane > 0 ? subX : 0;
      final sy = plane > 0 ? subY : 0;
      final sbWidth4 = (_miColEnd - c) >> sx;
      final sbHeight4 = (_miRowEnd - r) >> sy;
      final bd = blockDecoded[plane];
      for (var y = -1; y <= (sbSize4 >> sy); y++) {
        for (var x = -1; x <= (sbSize4 >> sx); x++) {
          var v = 0;
          if (y < 0 && x < sbWidth4) {
            v = 1;
          } else if (x < 0 && y < sbHeight4) {
            v = 1;
          }
          bd[(y + 1) * _bdStride + x + 1] = v;
        }
      }
      bd[((sbSize4 >> sy) + 1) * _bdStride] = 0;
    }
  }

  bool _blockDecoded(int plane, int y, int x) =>
      blockDecoded[plane][(y + 1) * _bdStride + x + 1] != 0;

  bool _isInside(int r, int c) =>
      c >= _miColStart && c < _miColEnd && r >= _miRowStart && r < _miRowEnd;

  // ---------------------------------------------------------------------
  // Loop restoration syntax.

  void _readLr(int r, int c, int bSize) {
    if (fh.allowIntrabc) return;
    final w = kNum4x4BlocksWide[bSize];
    final h = kNum4x4BlocksHigh[bSize];
    for (var plane = 0; plane < numPlanes; plane++) {
      if (fh.frameRestorationType[plane] == Av1Restore.none) continue;
      final sx = plane == 0 ? 0 : subX;
      final sy = plane == 0 ? 0 : subY;
      final unitSize = fh.loopRestorationSize[plane];
      final unitRows = lrUnitRows[plane];
      final unitCols = lrUnitCols[plane];
      final unitRowStart = (r * (4 >> sy) + unitSize - 1) ~/ unitSize;
      var unitRowEnd = ((r + h) * (4 >> sy) + unitSize - 1) ~/ unitSize;
      if (unitRowEnd > unitRows) unitRowEnd = unitRows;
      int numerator;
      int denominator;
      if (fh.useSuperres) {
        numerator = (4 >> sx) * fh.superresDenom;
        denominator = unitSize * 8;
      } else {
        numerator = 4 >> sx;
        denominator = unitSize;
      }
      final unitColStart = (c * numerator + denominator - 1) ~/ denominator;
      var unitColEnd = ((c + w) * numerator + denominator - 1) ~/ denominator;
      if (unitColEnd > unitCols) unitColEnd = unitCols;
      for (var ur = unitRowStart; ur < unitRowEnd; ur++) {
        for (var uc = unitColStart; uc < unitColEnd; uc++) {
          _readLrUnit(plane, ur * unitCols + uc);
        }
      }
    }
  }

  static const _wienerMin = [-5, -23, -17];
  static const _wienerMax = [10, 8, 46];
  static const _wienerK = [1, 2, 3];
  static const _sgrXqdMin = [-96, -32];
  static const _sgrXqdMax = [31, 95];

  void _readLrUnit(int plane, int unit) {
    int restorationType;
    final frameType = fh.frameRestorationType[plane];
    if (frameType == Av1Restore.wiener) {
      restorationType = _sd.flag(_cdf.useWiener, 0)
          ? Av1Restore.wiener
          : Av1Restore.none;
    } else if (frameType == Av1Restore.sgrproj) {
      restorationType = _sd.flag(_cdf.useSgrproj, 0)
          ? Av1Restore.sgrproj
          : Av1Restore.none;
    } else {
      restorationType = _sd.symbol(_cdf.restorationType, 0, 3);
    }
    lrType[plane][unit] = restorationType;
    if (restorationType == Av1Restore.wiener) {
      for (var pass = 0; pass < 2; pass++) {
        int firstCoeff;
        if (plane > 0) {
          firstCoeff = 1;
          lrWiener[plane][unit * 6 + pass * 3] = 0;
        } else {
          firstCoeff = 0;
        }
        for (var j = firstCoeff; j < 3; j++) {
          final v = _decodeSignedSubexpWithRefBool(
            _wienerMin[j],
            _wienerMax[j] + 1,
            _wienerK[j],
            _refLrWiener[plane][pass * 3 + j],
          );
          lrWiener[plane][unit * 6 + pass * 3 + j] = v;
          _refLrWiener[plane][pass * 3 + j] = v;
        }
      }
    } else if (restorationType == Av1Restore.sgrproj) {
      final set = _sd.literal(4);
      lrSgrSet[plane][unit] = set;
      for (var i = 0; i < 2; i++) {
        final radius = kSgrParams[set * 4 + i * 2];
        final min = _sgrXqdMin[i];
        final max = _sgrXqdMax[i];
        var v = 0;
        if (radius != 0) {
          v = _decodeSignedSubexpWithRefBool(
            min,
            max + 1,
            4,
            _refSgrXqd[plane][i],
          );
        } else if (i == 1) {
          v = ((1 << 7) - _refSgrXqd[plane][0]).clamp(min, max);
        }
        lrSgrXqd[plane][unit * 2 + i] = v;
        _refSgrXqd[plane][i] = v;
      }
    }
  }

  int _decodeSignedSubexpWithRefBool(int low, int high, int k, int r) {
    final x = _decodeUnsignedSubexpWithRefBool(high - low, k, r - low);
    return x + low;
  }

  int _decodeUnsignedSubexpWithRefBool(int mx, int k, int r) {
    final v = _decodeSubexpBool(mx, k);
    if ((r << 1) <= mx) return _inverseRecenter(r, v);
    return mx - 1 - _inverseRecenter(mx - 1 - r, v);
  }

  int _decodeSubexpBool(int numSyms, int k) {
    var i = 0;
    var mk = 0;
    while (true) {
      final b2 = i != 0 ? k + i - 1 : k;
      final a = 1 << b2;
      if (numSyms <= mk + 3 * a) {
        return _sd.ns(numSyms - mk) + mk;
      }
      if (_sd.literal(1) != 0) {
        i++;
        mk += a;
      } else {
        return _sd.literal(b2) + mk;
      }
    }
  }

  static int _inverseRecenter(int r, int v) {
    if (v > 2 * r) return v;
    if ((v & 1) != 0) return r - ((v + 1) >> 1);
    return r + (v >> 1);
  }

  // ---------------------------------------------------------------------
  // Partition.

  final Uint16List _tmpCdf = Uint16List(3);

  void _decodePartition(int r, int c, int bSize) {
    if (r >= miRows || c >= miCols) return;
    final availU = _isInside(r - 1, c);
    final availL = _isInside(r, c - 1);
    final num4x4 = kNum4x4BlocksWide[bSize];
    final halfBlock4x4 = num4x4 >> 1;
    final quarterBlock4x4 = halfBlock4x4 >> 1;
    final hasRows = (r + halfBlock4x4) < miRows;
    final hasCols = (c + halfBlock4x4) < miCols;
    int partition;
    if (bSize < _block8x8) {
      partition = 0;
    } else {
      final bsl = kMiWidthLog2[bSize];
      final above = availU && kMiWidthLog2[miSizes[(r - 1) * miCols + c]] < bsl
          ? 1
          : 0;
      final left = availL && kMiHeightLog2[miSizes[r * miCols + c - 1]] < bsl
          ? 1
          : 0;
      final ctx = left * 2 + above;
      Uint16List cdf;
      int n;
      switch (bsl) {
        case 1:
          cdf = _cdf.partitionW8;
          n = 4;
        case 2:
          cdf = _cdf.partitionW16;
          n = 10;
        case 3:
          cdf = _cdf.partitionW32;
          n = 10;
        case 4:
          cdf = _cdf.partitionW64;
          n = 10;
        default:
          cdf = _cdf.partitionW128;
          n = 8;
      }
      final off = ctx * (n + 1);
      if (hasRows && hasCols) {
        partition = _sd.symbol(cdf, off, n);
      } else if (hasCols) {
        // split_or_horz
        int p(int i) => cdf[off + i] - (i > 0 ? cdf[off + i - 1] : 0);
        var psum = p(2) + p(3) + p(4) + p(6) + p(7);
        if (bSize != _block128x128) psum += p(9);
        _tmpCdf
          ..[0] = (1 << 15) - psum
          ..[1] = 1 << 15
          ..[2] = 0;
        partition = _sd.symbol(_tmpCdf, 0, 2) == 1 ? 3 : 1;
      } else if (hasRows) {
        int p(int i) => cdf[off + i] - (i > 0 ? cdf[off + i - 1] : 0);
        var psum = p(1) + p(3) + p(4) + p(5) + p(6);
        if (bSize != _block128x128) psum += p(8);
        _tmpCdf
          ..[0] = (1 << 15) - psum
          ..[1] = 1 << 15
          ..[2] = 0;
        partition = _sd.symbol(_tmpCdf, 0, 2) == 1 ? 3 : 2;
      } else {
        partition = 3;
      }
    }
    final subSize = kPartitionSubsize[partition * 22 + bSize];
    final splitSize = kPartitionSubsize[3 * 22 + bSize];
    switch (partition) {
      case 0:
        _decodeBlock(r, c, subSize);
      case 1:
        _decodeBlock(r, c, subSize);
        if (hasRows) _decodeBlock(r + halfBlock4x4, c, subSize);
      case 2:
        _decodeBlock(r, c, subSize);
        if (hasCols) _decodeBlock(r, c + halfBlock4x4, subSize);
      case 3:
        _decodePartition(r, c, subSize);
        _decodePartition(r, c + halfBlock4x4, subSize);
        _decodePartition(r + halfBlock4x4, c, subSize);
        _decodePartition(r + halfBlock4x4, c + halfBlock4x4, subSize);
      case 4:
        _decodeBlock(r, c, splitSize);
        _decodeBlock(r, c + halfBlock4x4, splitSize);
        _decodeBlock(r + halfBlock4x4, c, subSize);
      case 5:
        _decodeBlock(r, c, subSize);
        _decodeBlock(r + halfBlock4x4, c, splitSize);
        _decodeBlock(r + halfBlock4x4, c + halfBlock4x4, splitSize);
      case 6:
        _decodeBlock(r, c, splitSize);
        _decodeBlock(r + halfBlock4x4, c, splitSize);
        _decodeBlock(r, c + halfBlock4x4, subSize);
      case 7:
        _decodeBlock(r, c, subSize);
        _decodeBlock(r, c + halfBlock4x4, splitSize);
        _decodeBlock(r + halfBlock4x4, c + halfBlock4x4, splitSize);
      case 8:
        _decodeBlock(r, c, subSize);
        _decodeBlock(r + quarterBlock4x4, c, subSize);
        _decodeBlock(r + quarterBlock4x4 * 2, c, subSize);
        if (r + quarterBlock4x4 * 3 < miRows) {
          _decodeBlock(r + quarterBlock4x4 * 3, c, subSize);
        }
      default:
        _decodeBlock(r, c, subSize);
        _decodeBlock(r, c + quarterBlock4x4, subSize);
        _decodeBlock(r, c + quarterBlock4x4 * 2, subSize);
        if (c + quarterBlock4x4 * 3 < miCols) {
          _decodeBlock(r, c + quarterBlock4x4 * 3, subSize);
        }
    }
  }

  // ---------------------------------------------------------------------
  // Block state.

  int _miRow = 0;
  int _miCol = 0;
  int _miSize = 0;
  bool _hasChroma = false;
  bool _availU = false;
  bool _availL = false;
  bool _availUChroma = false;
  bool _availLChroma = false;
  bool _skip = false;
  int _segmentId = 0;
  bool _lossless = false;
  bool _isInter = false;
  int _yMode = 0;
  int _uvMode = 0;
  int _angleDeltaY = 0;
  int _angleDeltaUV = 0;
  int _cflAlphaU = 0;
  int _cflAlphaV = 0;
  bool _useFilterIntra = false;
  int _filterIntraMode = 0;
  int _paletteSizeY = 0;
  int _paletteSizeUV = 0;
  final Int32List _paletteY = Int32List(8);
  final Int32List _paletteU = Int32List(8);
  final Int32List _paletteV = Int32List(8);
  final Uint8List _colorMapY = Uint8List(64 * 64);
  final Uint8List _colorMapUV = Uint8List(64 * 64);
  int _txSize = 0;
  int _mvRow = 0;
  int _mvCol = 0;
  int _maxLumaW = 0;
  int _maxLumaH = 0;
  int _planeTxType = 0;

  void _decodeBlock(int r, int c, int subSize) {
    _miRow = r;
    _miCol = c;
    _miSize = subSize;
    final bw4 = kNum4x4BlocksWide[subSize];
    final bh4 = kNum4x4BlocksHigh[subSize];
    if (bh4 == 1 && subY == 1 && (r & 1) == 0) {
      _hasChroma = false;
    } else if (bw4 == 1 && subX == 1 && (c & 1) == 0) {
      _hasChroma = false;
    } else {
      _hasChroma = numPlanes > 1;
    }
    _availU = _isInside(r - 1, c);
    _availL = _isInside(r, c - 1);
    _availUChroma = _availU;
    _availLChroma = _availL;
    if (_hasChroma) {
      if (subY == 1 && bh4 == 1) _availUChroma = _isInside(r - 2, c);
      if (subX == 1 && bw4 == 1) _availLChroma = _isInside(r, c - 2);
    } else {
      _availUChroma = false;
      _availLChroma = false;
    }
    _intraFrameModeInfo();
    _paletteTokens();
    _readBlockTxSize();
    if (_skip) _resetBlockContext(bw4, bh4);
    final rows = r + bh4 > miRows ? miRows - r : bh4;
    final cols = c + bw4 > miCols ? miCols - c : bw4;
    for (var y = 0; y < rows; y++) {
      final base = (r + y) * miCols + c;
      for (var x = 0; x < cols; x++) {
        final i = base + x;
        yModes[i] = _yMode;
        if (_hasChroma && !_isInter) uvModes[i] = _uvMode;
        isInters[i] = _isInter ? 1 : 0;
        written[i] = 1;
        if (_isInter) {
          mvs[i * 2] = _mvRow;
          mvs[i * 2 + 1] = _mvCol;
        }
      }
    }
    _computePrediction();
    _residual();
    for (var y = 0; y < rows; y++) {
      final base = (r + y) * miCols + c;
      for (var x = 0; x < cols; x++) {
        final i = base + x;
        skips[i] = _skip ? 1 : 0;
        miSizes[i] = subSize;
        segmentIds[i] = _segmentId;
        paletteSizes[0][i] = _paletteSizeY;
        paletteSizes[1][i] = _paletteSizeUV;
        for (var k = 0; k < _paletteSizeY; k++) {
          paletteColors[0][i * 8 + k] = _paletteY[k];
        }
        for (var k = 0; k < _paletteSizeUV; k++) {
          paletteColors[1][i * 8 + k] = _paletteU[k];
        }
        for (var k = 0; k < 4; k++) {
          deltaLfs[i * 4 + k] = _deltaLf[k];
        }
      }
    }
  }

  void _resetBlockContext(int bw4, int bh4) {
    for (var plane = 0; plane < 1 + 2 * (_hasChroma ? 1 : 0); plane++) {
      final sx = plane > 0 ? subX : 0;
      final sy = plane > 0 ? subY : 0;
      for (var i = _miCol >> sx; i < ((_miCol + bw4) >> sx); i++) {
        aboveLevelCtx[plane][i] = 0;
        aboveDcCtx[plane][i] = 0;
      }
      for (var i = _miRow >> sy; i < ((_miRow + bh4) >> sy); i++) {
        leftLevelCtx[plane][i - (_miRowStart >> sy)] = 0;
        leftDcCtx[plane][i - (_miRowStart >> sy)] = 0;
      }
    }
  }

  // ---------------------------------------------------------------------
  // Mode info.

  void _intraFrameModeInfo() {
    _skip = false;
    if (fh.segIdPreSkip) _intraSegmentId();
    _readSkip();
    if (!fh.segIdPreSkip) _intraSegmentId();
    _readCdef();
    _readDeltaQIndex();
    _readDeltaLf();
    _readDeltas = false;
    var useIntrabc = false;
    if (fh.allowIntrabc) useIntrabc = _sd.flag(_cdf.intrabc, 0);
    _useFilterIntra = false;
    _paletteSizeY = 0;
    _paletteSizeUV = 0;
    _angleDeltaY = 0;
    _angleDeltaUV = 0;
    if (useIntrabc) {
      _isInter = true;
      _yMode = _dcPred;
      _uvMode = _dcPred;
      _findMvStackIntrabc();
      _assignMvIntrabc();
    } else {
      _isInter = false;
      final aboveMode =
          kIntraModeContext[_availU
              ? yModes[(_miRow - 1) * miCols + _miCol]
              : _dcPred];
      final leftMode =
          kIntraModeContext[_availL
              ? yModes[_miRow * miCols + _miCol - 1]
              : _dcPred];
      _yMode = _sd.symbol(
        _cdf.intraFrameYMode,
        (aboveMode * 5 + leftMode) * 14,
        13,
      );
      _intraAngleInfoY();
      if (_hasChroma) {
        final bw = _blockWidth(_miSize);
        final bh = _blockHeight(_miSize);
        bool cflAllowed;
        if (_lossless && _planeResidualSize(_miSize, 1) == _block4x4) {
          cflAllowed = true;
        } else if (!_lossless && (bw > bh ? bw : bh) <= 32) {
          cflAllowed = true;
        } else {
          cflAllowed = false;
        }
        if (cflAllowed) {
          _uvMode = _sd.symbol(_cdf.uvModeCflAllowed, _yMode * 15, 14);
        } else {
          _uvMode = _sd.symbol(_cdf.uvModeCflNotAllowed, _yMode * 14, 13);
        }
        if (_uvMode == _uvCflPred) _readCflAlphas();
        _intraAngleInfoUv();
      }
      if (_miSize >= _block8x8 &&
          _blockWidth(_miSize) <= 64 &&
          _blockHeight(_miSize) <= 64 &&
          fh.allowScreenContentTools) {
        _paletteModeInfo();
      }
      _filterIntraModeInfo();
    }
  }

  void _intraSegmentId() {
    if (fh.segmentationEnabled) {
      _readSegmentId();
    } else {
      _segmentId = 0;
    }
    _lossless = fh.losslessArray[_segmentId];
  }

  void _readSegmentId() {
    var prevUL = -1;
    var prevU = -1;
    var prevL = -1;
    if (_availU && _availL) {
      prevUL = segmentIds[(_miRow - 1) * miCols + _miCol - 1];
    }
    if (_availU) prevU = segmentIds[(_miRow - 1) * miCols + _miCol];
    if (_availL) prevL = segmentIds[_miRow * miCols + _miCol - 1];
    int pred;
    if (prevU == -1) {
      pred = prevL == -1 ? 0 : prevL;
    } else if (prevL == -1) {
      pred = prevU;
    } else {
      pred = prevUL == prevU ? prevU : prevL;
    }
    if (_skip) {
      _segmentId = pred;
      return;
    }
    int ctx;
    if (prevUL < 0) {
      ctx = 0;
    } else if (prevUL == prevU && prevUL == prevL) {
      ctx = 2;
    } else if (prevUL == prevU || prevUL == prevL || prevU == prevL) {
      ctx = 1;
    } else {
      ctx = 0;
    }
    final v = _sd.symbol(_cdf.segmentId, ctx * 9, 8);
    _segmentId = _negDeinterleave(v, pred, fh.lastActiveSegId + 1);
  }

  static int _negDeinterleave(int diff, int ref, int max) {
    if (ref == 0) return diff;
    if (ref >= max - 1) return max - diff - 1;
    if (2 * ref < max) {
      if (diff <= 2 * ref) {
        if ((diff & 1) != 0) return ref + ((diff + 1) >> 1);
        return ref - (diff >> 1);
      }
      return diff;
    } else {
      if (diff <= 2 * (max - ref - 1)) {
        if ((diff & 1) != 0) return ref + ((diff + 1) >> 1);
        return ref - (diff >> 1);
      }
      return max - (diff + 1);
    }
  }

  void _readSkip() {
    if (fh.segIdPreSkip && fh.segFeatureActiveIdx(_segmentId, 6)) {
      _skip = true;
      return;
    }
    var ctx = 0;
    if (_availU) ctx += skips[(_miRow - 1) * miCols + _miCol];
    if (_availL) ctx += skips[_miRow * miCols + _miCol - 1];
    _skip = _sd.flag(_cdf.skip, ctx * 3);
  }

  void _readCdef() {
    if (_skip || fh.codedLossless || !seq.enableCdef || fh.allowIntrabc) {
      return;
    }
    final r = _miRow & ~15;
    final c = _miCol & ~15;
    if (cdefIdx[(r >> 4) * cdefStride + (c >> 4)] == -1) {
      final v = _sd.literal(fh.cdefBits);
      final w4 = kNum4x4BlocksWide[_miSize];
      final h4 = kNum4x4BlocksHigh[_miSize];
      for (var i = r; i < r + h4; i += 16) {
        for (var j = c; j < c + w4; j += 16) {
          _setCdef(i, j, v);
        }
      }
    }
  }

  void _readDeltaQIndex() {
    final sbSize = seq.use128 ? _block128x128 : _block64x64;
    if (_miSize == sbSize && _skip) return;
    if (_readDeltas) {
      var deltaQAbs = _sd.symbol(_cdf.deltaQ, 0, 4);
      if (deltaQAbs == 3) {
        final remBits = _sd.literal(3) + 1;
        final absBits = _sd.literal(remBits);
        deltaQAbs = absBits + (1 << remBits) + 1;
      }
      if (deltaQAbs != 0) {
        final sign = _sd.literal(1);
        final reduced = sign != 0 ? -deltaQAbs : deltaQAbs;
        _currentQIndex = (_currentQIndex + (reduced << fh.deltaQRes)).clamp(
          1,
          255,
        );
      }
    }
  }

  void _readDeltaLf() {
    final sbSize = seq.use128 ? _block128x128 : _block64x64;
    if (_miSize == sbSize && _skip) return;
    if (_readDeltas && fh.deltaLfPresent) {
      var frameLfCount = 1;
      if (fh.deltaLfMulti) frameLfCount = numPlanes > 1 ? 4 : 2;
      for (var i = 0; i < frameLfCount; i++) {
        int deltaLfAbs;
        if (fh.deltaLfMulti) {
          deltaLfAbs = _sd.symbol(_cdf.deltaLfMulti, i * 5, 4);
        } else {
          deltaLfAbs = _sd.symbol(_cdf.deltaLf, 0, 4);
        }
        if (deltaLfAbs == 3) {
          final n = _sd.literal(3) + 1;
          final absBits = _sd.literal(n);
          deltaLfAbs = absBits + (1 << n) + 1;
        }
        if (deltaLfAbs != 0) {
          final sign = _sd.literal(1);
          final reduced = sign != 0 ? -deltaLfAbs : deltaLfAbs;
          _deltaLf[i] = (_deltaLf[i] + (reduced << fh.deltaLfRes)).clamp(
            -63,
            63,
          );
        }
      }
    }
  }

  static bool _isDirectional(int mode) => mode >= _vPred && mode <= _d67Pred;

  void _intraAngleInfoY() {
    _angleDeltaY = 0;
    if (_miSize >= _block8x8 && _isDirectional(_yMode)) {
      _angleDeltaY = _sd.symbol(_cdf.angleDelta, (_yMode - _vPred) * 8, 7) - 3;
    }
  }

  void _intraAngleInfoUv() {
    _angleDeltaUV = 0;
    if (_miSize >= _block8x8 && _isDirectional(_uvMode)) {
      _angleDeltaUV =
          _sd.symbol(_cdf.angleDelta, (_uvMode - _vPred) * 8, 7) - 3;
    }
  }

  void _readCflAlphas() {
    final signs = _sd.symbol(_cdf.cflSign, 0, 8);
    final signU = (signs + 1) ~/ 3;
    final signV = (signs + 1) % 3;
    if (signU != 0) {
      final ctx = (signU - 1) * 3 + signV;
      _cflAlphaU = 1 + _sd.symbol(_cdf.cflAlpha, ctx * 17, 16);
      if (signU == 1) _cflAlphaU = -_cflAlphaU;
    } else {
      _cflAlphaU = 0;
    }
    if (signV != 0) {
      final ctx = (signV - 1) * 3 + signU;
      _cflAlphaV = 1 + _sd.symbol(_cdf.cflAlpha, ctx * 17, 16);
      if (signV == 1) _cflAlphaV = -_cflAlphaV;
    } else {
      _cflAlphaV = 0;
    }
  }

  int _clip1(int v) {
    final max = (1 << bitDepth) - 1;
    return v < 0
        ? 0
        : v > max
        ? max
        : v;
  }

  static int _ceilLog2(int x) {
    if (x < 2) return 0;
    var i = 1;
    var p = 2;
    while (p < x) {
      i++;
      p <<= 1;
    }
    return i;
  }

  final Int32List _paletteCache = Int32List(16);

  int _getPaletteCache(int plane) {
    var aboveN = 0;
    if (((_miRow * 4) % 64) != 0) {
      aboveN = paletteSizes[plane][(_miRow - 1) * miCols + _miCol];
    }
    var leftN = 0;
    if (_availL) leftN = paletteSizes[plane][_miRow * miCols + _miCol - 1];
    var aboveIdx = 0;
    var leftIdx = 0;
    var n = 0;
    final colors = paletteColors[plane];
    final aboveBase = ((_miRow - 1) * miCols + _miCol) * 8;
    final leftBase = (_miRow * miCols + _miCol - 1) * 8;
    while (aboveIdx < aboveN && leftIdx < leftN) {
      final aboveC = colors[aboveBase + aboveIdx];
      final leftC = colors[leftBase + leftIdx];
      if (leftC < aboveC) {
        if (n == 0 || leftC != _paletteCache[n - 1]) {
          _paletteCache[n++] = leftC;
        }
        leftIdx++;
      } else {
        if (n == 0 || aboveC != _paletteCache[n - 1]) {
          _paletteCache[n++] = aboveC;
        }
        aboveIdx++;
        if (leftC == aboveC) leftIdx++;
      }
    }
    while (aboveIdx < aboveN) {
      final val = colors[aboveBase + aboveIdx++];
      if (n == 0 || val != _paletteCache[n - 1]) _paletteCache[n++] = val;
    }
    while (leftIdx < leftN) {
      final val = colors[leftBase + leftIdx++];
      if (n == 0 || val != _paletteCache[n - 1]) _paletteCache[n++] = val;
    }
    return n;
  }

  static void _sort(Int32List a, int n) {
    for (var i = 1; i < n; i++) {
      final v = a[i];
      var j = i - 1;
      while (j >= 0 && a[j] > v) {
        a[j + 1] = a[j];
        j--;
      }
      a[j + 1] = v;
    }
  }

  void _paletteModeInfo() {
    final bsizeCtx = kMiWidthLog2[_miSize] + kMiHeightLog2[_miSize] - 2;
    if (_yMode == _dcPred) {
      var ctx = 0;
      if (_availU && paletteSizes[0][(_miRow - 1) * miCols + _miCol] > 0) {
        ctx++;
      }
      if (_availL && paletteSizes[0][_miRow * miCols + _miCol - 1] > 0) {
        ctx++;
      }
      if (_sd.flag(_cdf.paletteYMode, (bsizeCtx * 3 + ctx) * 3)) {
        _paletteSizeY = _sd.symbol(_cdf.paletteYSize, bsizeCtx * 8, 7) + 2;
        final cacheN = _getPaletteCache(0);
        var idx = 0;
        for (var i = 0; i < cacheN && idx < _paletteSizeY; i++) {
          if (_sd.literal(1) != 0) _paletteY[idx++] = _paletteCache[i];
        }
        if (idx < _paletteSizeY) {
          _paletteY[idx++] = _sd.literal(bitDepth);
        }
        var paletteBits = 0;
        if (idx < _paletteSizeY) {
          final minBits = bitDepth - 3;
          paletteBits = minBits + _sd.literal(2);
        }
        while (idx < _paletteSizeY) {
          var delta = _sd.literal(paletteBits);
          delta++;
          _paletteY[idx] = _clip1(_paletteY[idx - 1] + delta);
          final range = (1 << bitDepth) - _paletteY[idx] - 1;
          final cl = _ceilLog2(range);
          if (cl < paletteBits) paletteBits = cl;
          idx++;
        }
        _sort(_paletteY, _paletteSizeY);
      }
    }
    if (_hasChroma && _uvMode == _dcPred) {
      final ctx = _paletteSizeY > 0 ? 1 : 0;
      if (_sd.flag(_cdf.paletteUvMode, ctx * 3)) {
        _paletteSizeUV = _sd.symbol(_cdf.paletteUvSize, bsizeCtx * 8, 7) + 2;
        final cacheN = _getPaletteCache(1);
        var idx = 0;
        for (var i = 0; i < cacheN && idx < _paletteSizeUV; i++) {
          if (_sd.literal(1) != 0) _paletteU[idx++] = _paletteCache[i];
        }
        if (idx < _paletteSizeUV) {
          _paletteU[idx++] = _sd.literal(bitDepth);
        }
        var paletteBits = 0;
        if (idx < _paletteSizeUV) {
          final minBits = bitDepth - 3;
          paletteBits = minBits + _sd.literal(2);
        }
        while (idx < _paletteSizeUV) {
          final delta = _sd.literal(paletteBits);
          _paletteU[idx] = _clip1(_paletteU[idx - 1] + delta);
          final range = (1 << bitDepth) - _paletteU[idx];
          final cl = _ceilLog2(range);
          if (cl < paletteBits) paletteBits = cl;
          idx++;
        }
        _sort(_paletteU, _paletteSizeUV);
        if (_sd.literal(1) != 0) {
          final minBits = bitDepth - 4;
          final maxVal = 1 << bitDepth;
          final bits = minBits + _sd.literal(2);
          _paletteV[0] = _sd.literal(bitDepth);
          for (var i = 1; i < _paletteSizeUV; i++) {
            var delta = _sd.literal(bits);
            if (delta != 0) {
              if (_sd.literal(1) != 0) delta = -delta;
            }
            var val = _paletteV[i - 1] + delta;
            if (val < 0) val += maxVal;
            if (val >= maxVal) val -= maxVal;
            _paletteV[i] = _clip1(val);
          }
        } else {
          for (var i = 0; i < _paletteSizeUV; i++) {
            _paletteV[i] = _sd.literal(bitDepth);
          }
        }
      }
    }
  }

  void _filterIntraModeInfo() {
    _useFilterIntra = false;
    final bw = _blockWidth(_miSize);
    final bh = _blockHeight(_miSize);
    if (seq.enableFilterIntra &&
        _yMode == _dcPred &&
        _paletteSizeY == 0 &&
        (bw > bh ? bw : bh) <= 32) {
      _useFilterIntra = _sd.flag(_cdf.filterIntra, _miSize * 3);
      if (_useFilterIntra) {
        _filterIntraMode = _sd.symbol(_cdf.filterIntraMode, 0, 5);
      }
    }
  }

  // ---------------------------------------------------------------------
  // Palette tokens.

  final Int32List _scores = Int32List(8);
  final Int32List _colorOrder = Int32List(8);
  int _colorContextHash = 0;

  void _getPaletteColorContext(Uint8List map, int r, int c, int n) {
    for (var i = 0; i < 8; i++) {
      _scores[i] = 0;
      _colorOrder[i] = i;
    }
    if (c > 0) _scores[map[r * 64 + c - 1]] += 2;
    if (r > 0 && c > 0) _scores[map[(r - 1) * 64 + c - 1]] += 1;
    if (r > 0) _scores[map[(r - 1) * 64 + c]] += 2;
    for (var i = 0; i < 3; i++) {
      var maxScore = _scores[i];
      var maxIdx = i;
      for (var j = i + 1; j < n; j++) {
        if (_scores[j] > maxScore) {
          maxScore = _scores[j];
          maxIdx = j;
        }
      }
      if (maxIdx != i) {
        maxScore = _scores[maxIdx];
        final maxColorOrder = _colorOrder[maxIdx];
        for (var k = maxIdx; k > i; k--) {
          _scores[k] = _scores[k - 1];
          _colorOrder[k] = _colorOrder[k - 1];
        }
        _scores[i] = maxScore;
        _colorOrder[i] = maxColorOrder;
      }
    }
    _colorContextHash = _scores[0] * 1 + _scores[1] * 2 + _scores[2] * 2;
  }

  void _readColorMap(
    Uint8List map,
    int n,
    List<Uint16List> cdfs,
    int blockWidth,
    int blockHeight,
    int onscreenWidth,
    int onscreenHeight,
  ) {
    map[0] = _sd.ns(n);
    final cdf = cdfs[n - 2];
    for (var i = 1; i < onscreenHeight + onscreenWidth - 1; i++) {
      final jStart = i < onscreenWidth - 1 ? i : onscreenWidth - 1;
      final jEnd = i - onscreenHeight + 1 > 0 ? i - onscreenHeight + 1 : 0;
      for (var j = jStart; j >= jEnd; j--) {
        _getPaletteColorContext(map, i - j, j, n);
        final ctx = kPaletteColorContext[_colorContextHash];
        final idx = _sd.symbol(cdf, ctx * (n + 1), n);
        map[(i - j) * 64 + j] = _colorOrder[idx];
      }
    }
    for (var i = 0; i < onscreenHeight; i++) {
      for (var j = onscreenWidth; j < blockWidth; j++) {
        map[i * 64 + j] = map[i * 64 + onscreenWidth - 1];
      }
    }
    for (var i = onscreenHeight; i < blockHeight; i++) {
      for (var j = 0; j < blockWidth; j++) {
        map[i * 64 + j] = map[(onscreenHeight - 1) * 64 + j];
      }
    }
  }

  void _paletteTokens() {
    var blockHeight = _blockHeight(_miSize);
    var blockWidth = _blockWidth(_miSize);
    var onscreenHeight = (miRows - _miRow) * 4;
    if (blockHeight < onscreenHeight) onscreenHeight = blockHeight;
    var onscreenWidth = (miCols - _miCol) * 4;
    if (blockWidth < onscreenWidth) onscreenWidth = blockWidth;
    if (_paletteSizeY != 0) {
      _readColorMap(
        _colorMapY,
        _paletteSizeY,
        _cdf.paletteYColor,
        blockWidth,
        blockHeight,
        onscreenWidth,
        onscreenHeight,
      );
    }
    if (_paletteSizeUV != 0) {
      blockHeight >>= subY;
      blockWidth >>= subX;
      onscreenHeight >>= subY;
      onscreenWidth >>= subX;
      if (blockWidth < 4) {
        blockWidth += 2;
        onscreenWidth += 2;
      }
      if (blockHeight < 4) {
        blockHeight += 2;
        onscreenHeight += 2;
      }
      _readColorMap(
        _colorMapUV,
        _paletteSizeUV,
        _cdf.paletteUvColor,
        blockWidth,
        blockHeight,
        onscreenWidth,
        onscreenHeight,
      );
    }
  }

  // ---------------------------------------------------------------------
  // Transform size.

  int _getAboveTxWidth(int row, int col) {
    if (row == _miRow) {
      if (!_availU) return 64;
      final i = (row - 1) * miCols + col;
      if (skips[i] != 0 && isInters[i] != 0) return _blockWidth(miSizes[i]);
    }
    return kTxWidth[interTxSizes[(row - 1) * miCols + col]];
  }

  int _getLeftTxHeight(int row, int col) {
    if (col == _miCol) {
      if (!_availL) return 64;
      final i = row * miCols + col - 1;
      if (skips[i] != 0 && isInters[i] != 0) return _blockHeight(miSizes[i]);
    }
    return kTxHeight[interTxSizes[row * miCols + col - 1]];
  }

  void _readTxSize(bool allowSelect) {
    if (_lossless) {
      _txSize = _tx4x4;
      return;
    }
    final maxRectTxSize = kMaxTxSizeRect[_miSize];
    final maxTxDepth = kMaxTxDepth[_miSize];
    _txSize = maxRectTxSize;
    if (_miSize > _block4x4 && allowSelect && fh.txMode == 2) {
      final maxTxWidth = kTxWidth[maxRectTxSize];
      final maxTxHeight = kTxHeight[maxRectTxSize];
      int aboveW;
      int leftH;
      final ai = (_miRow - 1) * miCols + _miCol;
      final li = _miRow * miCols + _miCol - 1;
      if (_availU && isInters[ai] != 0) {
        aboveW = _blockWidth(miSizes[ai]);
      } else if (_availU) {
        aboveW = _getAboveTxWidth(_miRow, _miCol);
      } else {
        aboveW = 0;
      }
      if (_availL && isInters[li] != 0) {
        leftH = _blockHeight(miSizes[li]);
      } else if (_availL) {
        leftH = _getLeftTxHeight(_miRow, _miCol);
      } else {
        leftH = 0;
      }
      final ctx =
          (aboveW >= maxTxWidth ? 1 : 0) + (leftH >= maxTxHeight ? 1 : 0);
      int depth;
      if (maxTxDepth == 4) {
        depth = _sd.symbol(_cdf.tx64x64, ctx * 4, 3);
      } else if (maxTxDepth == 3) {
        depth = _sd.symbol(_cdf.tx32x32, ctx * 4, 3);
      } else if (maxTxDepth == 2) {
        depth = _sd.symbol(_cdf.tx16x16, ctx * 4, 3);
      } else {
        depth = _sd.symbol(_cdf.tx8x8, ctx * 3, 2);
      }
      for (var i = 0; i < depth; i++) {
        _txSize = kSplitTxSize[_txSize];
      }
    }
  }

  void _readBlockTxSize() {
    final bw4 = kNum4x4BlocksWide[_miSize];
    final bh4 = kNum4x4BlocksHigh[_miSize];
    if (fh.txMode == 2 &&
        _miSize > _block4x4 &&
        _isInter &&
        !_skip &&
        !_lossless) {
      final maxTxSz = kMaxTxSizeRect[_miSize];
      final txW4 = kTxWidth[maxTxSz] ~/ 4;
      final txH4 = kTxHeight[maxTxSz] ~/ 4;
      for (var row = _miRow; row < _miRow + bh4; row += txH4) {
        for (var col = _miCol; col < _miCol + bw4; col += txW4) {
          _readVarTxSize(row, col, maxTxSz, 0);
        }
      }
    } else {
      _readTxSize(!_skip || !_isInter);
      for (var row = _miRow; row < _miRow + bh4 && row < miRows; row++) {
        for (var col = _miCol; col < _miCol + bw4 && col < miCols; col++) {
          interTxSizes[row * miCols + col] = _txSize;
        }
      }
    }
  }

  void _readVarTxSize(int row, int col, int txSz, int depth) {
    if (row >= miRows || col >= miCols) return;
    var split = false;
    if (txSz != _tx4x4 && depth != 2) {
      final above = _getAboveTxWidth(row, col) < kTxWidth[txSz] ? 1 : 0;
      final left = _getLeftTxHeight(row, col) < kTxHeight[txSz] ? 1 : 0;
      final bw = _blockWidth(_miSize);
      final bh = _blockHeight(_miSize);
      var size = bw > bh ? bw : bh;
      if (size > 64) size = 64;
      final maxTxSz = _findTxSize(size, size);
      final txSzSqrUp = kTxSizeSqrUp[txSz];
      final ctx =
          (txSzSqrUp != maxTxSz ? 1 : 0) * 3 + (4 - maxTxSz) * 6 + above + left;
      split = _sd.flag(_cdf.txfmSplit, ctx * 3);
    }
    final w4 = kTxWidth[txSz] ~/ 4;
    final h4 = kTxHeight[txSz] ~/ 4;
    if (split) {
      final subTxSz = kSplitTxSize[txSz];
      final stepW = kTxWidth[subTxSz] ~/ 4;
      final stepH = kTxHeight[subTxSz] ~/ 4;
      for (var i = 0; i < h4; i += stepH) {
        for (var j = 0; j < w4; j += stepW) {
          _readVarTxSize(row + i, col + j, subTxSz, depth + 1);
        }
      }
    } else {
      for (var i = 0; i < h4; i++) {
        for (var j = 0; j < w4; j++) {
          if (row + i < miRows && col + j < miCols) {
            interTxSizes[(row + i) * miCols + col + j] = txSz;
          }
        }
      }
      _txSize = txSz;
    }
  }

  static int _findTxSize(int w, int h) {
    var txSz = 0;
    for (; txSz < 19; txSz++) {
      if (kTxWidth[txSz] == w && kTxHeight[txSz] == h) break;
    }
    return txSz;
  }

  int _planeResidualSize(int subsize, int plane) {
    final sx = plane > 0 ? subX : 0;
    final sy = plane > 0 ? subY : 0;
    return kSubsampledSize[subsize * 4 + sx * 2 + sy];
  }

  // ---------------------------------------------------------------------
  // Intra block copy: MV prediction and inter prediction.

  final Int32List _refStackMv = Int32List(9 * 2);
  final Int32List _weightStack = Int32List(9);
  int _numMvFound = 0;

  void _lowerPrecision(Int32List mv, int i) {
    // force_integer_mv is 1 for intra frames.
    for (var k = 0; k < 2; k++) {
      final v = mv[i + k];
      final a = v.abs();
      final aInt = (a + 3) >> 3;
      mv[i + k] = v > 0 ? aInt << 3 : -(aInt << 3);
    }
  }

  final Int32List _candMv = Int32List(2);

  void _addRefMvCandidate(int mvRow, int mvCol, int weight) {
    final i = mvRow * miCols + mvCol;
    if (isInters[i] == 0) return;
    // RefFrames[cand][0] is INTRA_FRAME for intra block copy blocks.
    _candMv[0] = mvs[i * 2];
    _candMv[1] = mvs[i * 2 + 1];
    _lowerPrecision(_candMv, 0);
    for (var idx = 0; idx < _numMvFound; idx++) {
      if (_refStackMv[idx * 2] == _candMv[0] &&
          _refStackMv[idx * 2 + 1] == _candMv[1]) {
        _weightStack[idx] += weight;
        return;
      }
    }
    if (_numMvFound < 8) {
      _refStackMv[_numMvFound * 2] = _candMv[0];
      _refStackMv[_numMvFound * 2 + 1] = _candMv[1];
      _weightStack[_numMvFound] = weight;
      _numMvFound++;
    }
  }

  void _scanRow(int deltaRow0) {
    var deltaRow = deltaRow0;
    final bw4 = kNum4x4BlocksWide[_miSize];
    var end4 = bw4 < miCols - _miCol ? bw4 : miCols - _miCol;
    if (end4 > 16) end4 = 16;
    var deltaCol = 0;
    final useStep16 = bw4 >= 16;
    if (deltaRow.abs() > 1) {
      deltaRow += _miRow & 1;
      deltaCol = 1 - (_miCol & 1);
    }
    var i = 0;
    while (i < end4) {
      final mvRow = _miRow + deltaRow;
      final mvCol = _miCol + deltaCol + i;
      if (!_isInside(mvRow, mvCol)) break;
      var len = kNum4x4BlocksWide[miSizes[mvRow * miCols + mvCol]];
      if (bw4 < len) len = bw4;
      if (deltaRow.abs() > 1 && len < 2) len = 2;
      if (useStep16 && len < 4) len = 4;
      _addRefMvCandidate(mvRow, mvCol, len * 2);
      i += len;
    }
  }

  void _scanCol(int deltaCol0) {
    var deltaCol = deltaCol0;
    final bh4 = kNum4x4BlocksHigh[_miSize];
    var end4 = bh4 < miRows - _miRow ? bh4 : miRows - _miRow;
    if (end4 > 16) end4 = 16;
    var deltaRow = 0;
    final useStep16 = bh4 >= 16;
    if (deltaCol.abs() > 1) {
      deltaRow = 1 - (_miRow & 1);
      deltaCol += _miCol & 1;
    }
    var i = 0;
    while (i < end4) {
      final mvRow = _miRow + deltaRow + i;
      final mvCol = _miCol + deltaCol;
      if (!_isInside(mvRow, mvCol)) break;
      var len = kNum4x4BlocksHigh[miSizes[mvRow * miCols + mvCol]];
      if (bh4 < len) len = bh4;
      if (deltaCol.abs() > 1 && len < 2) len = 2;
      if (useStep16 && len < 4) len = 4;
      _addRefMvCandidate(mvRow, mvCol, len * 2);
      i += len;
    }
  }

  void _scanPoint(int deltaRow, int deltaCol) {
    final mvRow = _miRow + deltaRow;
    final mvCol = _miCol + deltaCol;
    if (_isInside(mvRow, mvCol) && written[mvRow * miCols + mvCol] != 0) {
      _addRefMvCandidate(mvRow, mvCol, 4);
    }
  }

  void _findMvStackIntrabc() {
    final bw4 = kNum4x4BlocksWide[_miSize];
    final bh4 = kNum4x4BlocksHigh[_miSize];
    _numMvFound = 0;
    _scanRow(-1);
    _scanCol(-1);
    if ((bw4 > bh4 ? bw4 : bh4) <= 16) _scanPoint(-1, bw4);
    final numNearest = _numMvFound;
    for (var idx = 0; idx < numNearest; idx++) {
      _weightStack[idx] += 640;
    }
    _scanPoint(-1, -1);
    _scanRow(-3);
    _scanCol(-3);
    if (bh4 > 1) _scanRow(-5);
    if (bw4 > 1) _scanCol(-5);
    _sortStack(0, numNearest);
    _sortStack(numNearest, _numMvFound);
    for (var idx = _numMvFound; idx < 2; idx++) {
      _refStackMv[idx * 2] = 0;
      _refStackMv[idx * 2 + 1] = 0;
    }
    // Context and clamping process.
    final bw = _blockWidth(_miSize);
    final bh = _blockHeight(_miSize);
    for (var idx = 0; idx < _numMvFound; idx++) {
      _refStackMv[idx * 2] = _clampMvRow(_refStackMv[idx * 2], 128 + bh * 8);
      _refStackMv[idx * 2 + 1] = _clampMvCol(
        _refStackMv[idx * 2 + 1],
        128 + bw * 8,
      );
    }
  }

  void _sortStack(int start, int end0) {
    var end = end0;
    while (end > start) {
      var newEnd = start;
      for (var idx = start + 1; idx < end; idx++) {
        if (_weightStack[idx - 1] < _weightStack[idx]) {
          final w = _weightStack[idx - 1];
          _weightStack[idx - 1] = _weightStack[idx];
          _weightStack[idx] = w;
          for (var k = 0; k < 2; k++) {
            final t = _refStackMv[(idx - 1) * 2 + k];
            _refStackMv[(idx - 1) * 2 + k] = _refStackMv[idx * 2 + k];
            _refStackMv[idx * 2 + k] = t;
          }
          newEnd = idx;
        }
      }
      end = newEnd;
    }
  }

  int _clampMvRow(int mvec, int border) {
    final bh4 = kNum4x4BlocksHigh[_miSize];
    final mbToTopEdge = -((_miRow * 4) * 8);
    final mbToBottomEdge = ((miRows - bh4 - _miRow) * 4) * 8;
    return mvec.clamp(mbToTopEdge - border, mbToBottomEdge + border);
  }

  int _clampMvCol(int mvec, int border) {
    final bw4 = kNum4x4BlocksWide[_miSize];
    final mbToLeftEdge = -((_miCol * 4) * 8);
    final mbToRightEdge = ((miCols - bw4 - _miCol) * 4) * 8;
    return mvec.clamp(mbToLeftEdge - border, mbToRightEdge + border);
  }

  void _assignMvIntrabc() {
    var predRow = _refStackMv[0];
    var predCol = _refStackMv[1];
    if (predRow == 0 && predCol == 0) {
      predRow = _refStackMv[2];
      predCol = _refStackMv[3];
    }
    if (predRow == 0 && predCol == 0) {
      final sbSize4 = seq.use128 ? 32 : 16;
      if (_miRow - sbSize4 < _miRowStart) {
        predRow = 0;
        predCol = -(sbSize4 * 4 + 256) * 8;
      } else {
        predRow = -(sbSize4 * 4 * 8);
        predCol = 0;
      }
    }
    // read_mv(0) with MvCtx = MV_INTRABC_CONTEXT.
    var diffRow = 0;
    var diffCol = 0;
    final joint = _sd.symbol(_cdf.mvJoint, 0, 4);
    if (joint == 2 || joint == 3) diffRow = _readMvComponent(0);
    if (joint == 1 || joint == 3) diffCol = _readMvComponent(1);
    _mvRow = predRow + diffRow;
    _mvCol = predCol + diffCol;
  }

  int _readMvComponent(int comp) {
    final sign = _sd.flag(_cdf.mvSign, comp * 3);
    final mvClass = _sd.symbol(_cdf.mvClass, comp * 12, 11);
    int mag;
    if (mvClass == 0) {
      final class0Bit = _sd.flag(_cdf.mvClass0Bit, comp * 3) ? 1 : 0;
      // force_integer_mv: fr = 3, hp = 1.
      mag = ((class0Bit << 3) | (3 << 1) | 1) + 1;
    } else {
      var d = 0;
      for (var i = 0; i < mvClass; i++) {
        final bit = _sd.flag(_cdf.mvBit, (comp * 10 + i) * 3) ? 1 : 0;
        d |= bit << i;
      }
      mag = 2 << (mvClass + 2);
      mag += ((d << 3) | (3 << 1) | 1) + 1;
    }
    return sign ? -mag : mag;
  }

  final Int32List _intermediate = Int32List((128 + 8) * 128);

  void _predictIntrabc(int plane, int x, int y, int w, int h) {
    final sx = plane == 0 ? 0 : subX;
    final sy = plane == 0 ? 0 : subY;
    final round0 = bitDepth == 12 ? 5 : 3;
    final round1 = bitDepth == 12 ? 9 : 11;
    final origX = (x << 4) + ((2 * _mvCol) >> sx) + 8;
    final origY = (y << 4) + ((2 * _mvRow) >> sy) + 8;
    final baseX = origX * (1 << 14) - (8 << 14);
    final baseY = origY * (1 << 14) - (8 << 14);
    final startX = ((baseX + 128) >> 8) + 32;
    final startY = ((baseY + 128) >> 8) + 32;
    final lastX = ((miCols * 4 + sx) >> sx) - 1;
    final lastY = ((miRows * 4 + sy) >> sy) - 1;
    final interH = h + 7;
    final ref = planes[plane];
    final stride = planeStride[plane];
    final filtX = (startX >> 6) & 15;
    final filtY = (startY >> 6) & 15;
    final mid = _intermediate;
    for (var r = 0; r < interH; r++) {
      var ry = (startY >> 10) + r - 3;
      if (ry < 0) ry = 0;
      if (ry > lastY) ry = lastY;
      for (var c = 0; c < w; c++) {
        var s = 0;
        final px = (startX >> 10) + c;
        for (var t = 0; t < 8; t++) {
          var rx = px + t - 3;
          if (rx < 0) rx = 0;
          if (rx > lastX) rx = lastX;
          s += kSubpelFilters[(3 * 16 + filtX) * 8 + t] * ref[ry * stride + rx];
        }
        mid[r * w + c] = (s + (1 << (round0 - 1))) >> round0;
      }
    }
    final out = planes[plane];
    for (var r = 0; r < h; r++) {
      for (var c = 0; c < w; c++) {
        var s = 0;
        for (var t = 0; t < 8; t++) {
          s += kSubpelFilters[(3 * 16 + filtY) * 8 + t] * mid[(r + t) * w + c];
        }
        out[(y + r) * stride + x + c] = _clip1(
          (s + (1 << (round1 - 1))) >> round1,
        );
      }
    }
  }

  void _computePrediction() {
    if (!_isInter) return;
    for (var plane = 0; plane < 1 + (_hasChroma ? 2 : 0); plane++) {
      final planeSz = _planeResidualSize(_miSize, plane);
      final num4x4W = kNum4x4BlocksWide[planeSz];
      final num4x4H = kNum4x4BlocksHigh[planeSz];
      final sx = plane > 0 ? subX : 0;
      final sy = plane > 0 ? subY : 0;
      final baseX = (_miCol >> sx) * 4;
      final baseY = (_miRow >> sy) * 4;
      _predictIntrabc(plane, baseX, baseY, num4x4W * 4, num4x4H * 4);
    }
  }

  // ---------------------------------------------------------------------
  // Residual.

  void _residual() {
    final sbMask = seq.use128 ? 31 : 15;
    final bw = _blockWidth(_miSize);
    final bh = _blockHeight(_miSize);
    final widthChunks = bw >> 6 > 1 ? bw >> 6 : 1;
    final heightChunks = bh >> 6 > 1 ? bh >> 6 : 1;
    final miSizeChunk = (widthChunks > 1 || heightChunks > 1)
        ? _block64x64
        : _miSize;
    for (var chunkY = 0; chunkY < heightChunks; chunkY++) {
      for (var chunkX = 0; chunkX < widthChunks; chunkX++) {
        final miRowChunk = _miRow + (chunkY << 4);
        final miColChunk = _miCol + (chunkX << 4);
        for (var plane = 0; plane < 1 + (_hasChroma ? 2 : 0); plane++) {
          final txSz = _lossless ? _tx4x4 : _getTxSize(plane, _txSize);
          final stepX = kTxWidth[txSz] >> 2;
          final stepY = kTxHeight[txSz] >> 2;
          final planeSz = _planeResidualSize(miSizeChunk, plane);
          final num4x4W = kNum4x4BlocksWide[planeSz];
          final num4x4H = kNum4x4BlocksHigh[planeSz];
          final sx = plane > 0 ? subX : 0;
          final sy = plane > 0 ? subY : 0;
          final baseX = (miColChunk >> sx) * 4;
          final baseY = (miRowChunk >> sy) * 4;
          if (_isInter && !_lossless && plane == 0) {
            _transformTree(baseX, baseY, num4x4W * 4, num4x4H * 4);
          } else {
            final baseXBlock = (_miCol >> sx) * 4;
            final baseYBlock = (_miRow >> sy) * 4;
            for (var y = 0; y < num4x4H; y += stepY) {
              for (var x = 0; x < num4x4W; x += stepX) {
                _transformBlock(
                  plane,
                  baseXBlock,
                  baseYBlock,
                  txSz,
                  x + ((chunkX << 4) >> sx),
                  y + ((chunkY << 4) >> sy),
                  sbMask,
                );
              }
            }
          }
        }
      }
    }
  }

  void _transformTree(int startX, int startY, int w, int h) {
    final maxX = miCols * 4;
    final maxY = miRows * 4;
    if (startX >= maxX || startY >= maxY) return;
    final row = startY >> 2;
    final col = startX >> 2;
    final lumaTxSz = interTxSizes[row * miCols + col];
    final lumaW = kTxWidth[lumaTxSz];
    final lumaH = kTxHeight[lumaTxSz];
    if (w <= lumaW && h <= lumaH) {
      final txSz = _findTxSize(w, h);
      _transformBlock(0, startX, startY, txSz, 0, 0, seq.use128 ? 31 : 15);
    } else {
      if (w > h) {
        _transformTree(startX, startY, w ~/ 2, h);
        _transformTree(startX + w ~/ 2, startY, w ~/ 2, h);
      } else if (w < h) {
        _transformTree(startX, startY, w, h ~/ 2);
        _transformTree(startX, startY + h ~/ 2, w, h ~/ 2);
      } else {
        _transformTree(startX, startY, w ~/ 2, h ~/ 2);
        _transformTree(startX + w ~/ 2, startY, w ~/ 2, h ~/ 2);
        _transformTree(startX, startY + h ~/ 2, w ~/ 2, h ~/ 2);
        _transformTree(startX + w ~/ 2, startY + h ~/ 2, w ~/ 2, h ~/ 2);
      }
    }
  }

  int _getTxSize(int plane, int txSz) {
    if (plane == 0) return txSz;
    final uvTx = kMaxTxSizeRect[_planeResidualSize(_miSize, plane)];
    if (kTxWidth[uvTx] == 64 || kTxHeight[uvTx] == 64) {
      if (kTxWidth[uvTx] == 16) return _tx16x32;
      if (kTxHeight[uvTx] == 16) return _tx32x16;
      return _tx32x32;
    }
    return uvTx;
  }

  void _transformBlock(
    int plane,
    int baseX,
    int baseY,
    int txSz,
    int x,
    int y,
    int sbMask,
  ) {
    final startX = baseX + 4 * x;
    final startY = baseY + 4 * y;
    final sx = plane > 0 ? subX : 0;
    final sy = plane > 0 ? subY : 0;
    final row = (startY << sy) >> 2;
    final col = (startX << sx) >> 2;
    final subBlockMiRow = row & sbMask;
    final subBlockMiCol = col & sbMask;
    final stepX = kTxWidth[txSz] >> 2;
    final stepY = kTxHeight[txSz] >> 2;
    final maxX = (miCols * 4) >> sx;
    final maxY = (miRows * 4) >> sy;
    if (startX >= maxX || startY >= maxY) return;
    if (!_isInter) {
      if ((plane == 0 && _paletteSizeY != 0) ||
          (plane != 0 && _paletteSizeUV != 0)) {
        _predictPalette(plane, startX, startY, x, y, txSz);
      } else {
        final isCfl = plane > 0 && _uvMode == _uvCflPred;
        int mode;
        if (plane == 0) {
          mode = _yMode;
        } else {
          mode = isCfl ? _dcPred : _uvMode;
        }
        final log2W = kTxWidthLog2[txSz];
        final log2H = kTxHeightLog2[txSz];
        _predictIntra(
          plane,
          startX,
          startY,
          (plane == 0 ? _availL : _availLChroma) || x > 0,
          (plane == 0 ? _availU : _availUChroma) || y > 0,
          _blockDecoded(
            plane,
            (subBlockMiRow >> sy) - 1,
            (subBlockMiCol >> sx) + stepX,
          ),
          _blockDecoded(
            plane,
            (subBlockMiRow >> sy) + stepY,
            (subBlockMiCol >> sx) - 1,
          ),
          mode,
          log2W,
          log2H,
        );
        if (isCfl) _predictChromaFromLuma(plane, startX, startY, txSz);
      }
      if (plane == 0) {
        _maxLumaW = startX + stepX * 4;
        _maxLumaH = startY + stepY * 4;
      }
    }
    if (!_skip) {
      final eob = _coeffs(plane, startX, startY, txSz);
      if (eob > 0) _reconstruct(plane, startX, startY, txSz);
    }
    final lf = lfTxSizes[plane];
    final lfStride = lfTxStride[plane];
    final lfRows = lf.length ~/ lfStride;
    final bd = blockDecoded[plane];
    for (var i = 0; i < stepY; i++) {
      for (var j = 0; j < stepX; j++) {
        final lr = (row >> sy) + i;
        final lc = (col >> sx) + j;
        if (lr < lfRows && lc < lfStride) lf[lr * lfStride + lc] = txSz;
        bd[((subBlockMiRow >> sy) + i + 1) * _bdStride +
                (subBlockMiCol >> sx) +
                j +
                1] =
            1;
      }
    }
  }

  // ---------------------------------------------------------------------
  // Coefficients.

  final Int32List _quant = Int32List(1024);
  final Int32List _dequant = Int32List(64 * 64);
  final Av1InverseTransform _itx = Av1InverseTransform();

  int _getTxSet(int txSz) {
    final txSzSqr = kTxSizeSqr[txSz];
    final txSzSqrUp = kTxSizeSqrUp[txSz];
    if (txSzSqrUp > _tx32x32) return 0;
    if (_isInter) {
      if (fh.reducedTxSet || txSzSqrUp == _tx32x32) return 3;
      if (txSzSqr == 2) return 2;
      return 1;
    } else {
      if (txSzSqrUp == _tx32x32) return 0;
      if (fh.reducedTxSet) return 2;
      if (txSzSqr == 2) return 2;
      return 1;
    }
  }

  void _transformType(int x4, int y4, int txSz) {
    final set = _getTxSet(txSz);
    var txType = _dctDct;
    final qidx = fh.segmentationEnabled
        ? fh.getQIndex(true, _segmentId, _currentQIndex)
        : fh.baseQIdx;
    if (set > 0 && qidx > 0) {
      final sqr = kTxSizeSqr[txSz];
      if (_isInter) {
        if (set == 1) {
          txType =
              kTxTypeInterInvSet1[_sd.symbol(_cdf.interTxSet1, sqr * 17, 16)];
        } else if (set == 2) {
          txType = kTxTypeInterInvSet2[_sd.symbol(_cdf.interTxSet2, 0, 12)];
        } else {
          txType =
              kTxTypeInterInvSet3[_sd.symbol(_cdf.interTxSet3, sqr * 3, 2)];
        }
      } else {
        final intraDir = _useFilterIntra
            ? kFilterIntraModeToIntraDir[_filterIntraMode]
            : _yMode;
        if (set == 1) {
          txType =
              kTxTypeIntraInvSet1[_sd.symbol(
                _cdf.intraTxSet1,
                (sqr * 13 + intraDir) * 8,
                7,
              )];
        } else {
          txType =
              kTxTypeIntraInvSet2[_sd.symbol(
                _cdf.intraTxSet2,
                (sqr * 13 + intraDir) * 6,
                5,
              )];
        }
      }
    }
    final w4 = kTxWidth[txSz] >> 2;
    final h4 = kTxHeight[txSz] >> 2;
    for (var j = 0; j < h4; j++) {
      if (y4 + j >= miRows) break;
      for (var i = 0; i < w4; i++) {
        if (x4 + i >= miCols) break;
        txTypes[(y4 + j) * miCols + x4 + i] = txType;
      }
    }
  }

  bool _isTxTypeInSet(int txSet, int txType) => _isInter
      ? kTxTypeInSetInter[txSet * 16 + txType] != 0
      : kTxTypeInSetIntra[txSet * 16 + txType] != 0;

  int _computeTxType(int plane, int txSz, int blockX, int blockY) {
    final txSzSqrUp = kTxSizeSqrUp[txSz];
    if (_lossless || txSzSqrUp > _tx32x32) return _dctDct;
    final txSet = _getTxSet(txSz);
    if (plane == 0) return txTypes[blockY * miCols + blockX];
    if (_isInter) {
      var x4 = blockX << subX;
      var y4 = blockY << subY;
      if (x4 < _miCol) x4 = _miCol;
      if (y4 < _miRow) y4 = _miRow;
      final txType = txTypes[y4 * miCols + x4];
      if (!_isTxTypeInSet(txSet, txType)) return _dctDct;
      return txType;
    }
    final txType = kModeToTxfm[_uvMode];
    if (!_isTxTypeInSet(txSet, txType)) return _dctDct;
    return txType;
  }

  static int _txClass(int txType) {
    if (txType == _vDct || txType == _vAdst || txType == _vFlipadst) {
      return 2;
    }
    if (txType == _hDct || txType == _hAdst || txType == _hFlipadst) {
      return 1;
    }
    return 0;
  }

  List<int> _scanFor(int txSz) {
    if (txSz == _tx16x64) return kDefaultScan16x32;
    if (txSz == _tx64x16) return kDefaultScan32x16;
    if (kTxSizeSqrUp[txSz] == _tx64x64) return kDefaultScan32x32;
    if (_planeTxType == _idtx) return _defaultScan(txSz);
    final preferRow =
        _planeTxType == _vDct ||
        _planeTxType == _vAdst ||
        _planeTxType == _vFlipadst;
    final preferCol =
        _planeTxType == _hDct ||
        _planeTxType == _hAdst ||
        _planeTxType == _hFlipadst;
    if (preferRow) {
      return switch (txSz) {
        0 => kMrowScan4x4,
        5 => kMrowScan4x8,
        6 => kMrowScan8x4,
        1 => kMrowScan8x8,
        7 => kMrowScan8x16,
        8 => kMrowScan16x8,
        2 => kMrowScan16x16,
        13 => kMrowScan4x16,
        _ => kMrowScan16x4,
      };
    }
    if (preferCol) {
      return switch (txSz) {
        0 => kMcolScan4x4,
        5 => kMcolScan4x8,
        6 => kMcolScan8x4,
        1 => kMcolScan8x8,
        7 => kMcolScan8x16,
        8 => kMcolScan16x8,
        2 => kMcolScan16x16,
        13 => kMcolScan4x16,
        _ => kMcolScan16x4,
      };
    }
    return _defaultScan(txSz);
  }

  static List<int> _defaultScan(int txSz) => switch (txSz) {
    0 => kDefaultScan4x4,
    5 => kDefaultScan4x8,
    6 => kDefaultScan8x4,
    1 => kDefaultScan8x8,
    7 => kDefaultScan8x16,
    8 => kDefaultScan16x8,
    2 => kDefaultScan16x16,
    9 => kDefaultScan16x32,
    10 => kDefaultScan32x16,
    13 => kDefaultScan4x16,
    14 => kDefaultScan16x4,
    15 => kDefaultScan8x32,
    16 => kDefaultScan32x8,
    _ => kDefaultScan32x32,
  };

  int _coeffs(int plane, int startX, int startY, int txSz) {
    final x4 = startX >> 2;
    final y4 = startY >> 2;
    final w4 = kTxWidth[txSz] >> 2;
    final h4 = kTxHeight[txSz] >> 2;
    final txSzCtx = (kTxSizeSqr[txSz] + kTxSizeSqrUp[txSz] + 1) >> 1;
    final ptype = plane > 0 ? 1 : 0;
    final segEob = (txSz == _tx16x64 || txSz == _tx64x16)
        ? 512
        : (kTxWidth[txSz] * kTxHeight[txSz] > 1024
              ? 1024
              : kTxWidth[txSz] * kTxHeight[txSz]);
    final quant = _quant;
    for (var c = 0; c < segEob; c++) {
      quant[c] = 0;
    }
    var eob = 0;
    var culLevel = 0;
    var dcCategory = 0;
    var maxX4 = miCols;
    var maxY4 = miRows;
    if (plane > 0) {
      maxX4 >>= subX;
      maxY4 >>= subY;
    }
    final aLevel = aboveLevelCtx[plane];
    final aDc = aboveDcCtx[plane];
    final lLevel = leftLevelCtx[plane];
    final lDc = leftDcCtx[plane];
    final leftBase = _miRowStart >> (plane > 0 ? subY : 0);
    // all_zero context.
    int allZeroCtx;
    final bsize = _planeResidualSize(_miSize, plane);
    final bw = _blockWidth(bsize);
    final bh = _blockHeight(bsize);
    final w = kTxWidth[txSz];
    final h = kTxHeight[txSz];
    if (plane == 0) {
      var top = 0;
      var left = 0;
      for (var k = 0; k < w4; k++) {
        if (x4 + k < maxX4 && aLevel[x4 + k] > top) top = aLevel[x4 + k];
      }
      for (var k = 0; k < h4; k++) {
        if (y4 + k < maxY4 && lLevel[y4 + k - leftBase] > left) {
          left = lLevel[y4 + k - leftBase];
        }
      }
      final mx = top > left ? top : left;
      final mn = top < left ? top : left;
      if (bw == w && bh == h) {
        allZeroCtx = 0;
      } else if (top == 0 && left == 0) {
        allZeroCtx = 1;
      } else if (top == 0 || left == 0) {
        allZeroCtx = 2 + (mx > 3 ? 1 : 0);
      } else if (mx <= 3) {
        allZeroCtx = 4;
      } else if (mn <= 3) {
        allZeroCtx = 5;
      } else {
        allZeroCtx = 6;
      }
    } else {
      var above = 0;
      var left = 0;
      for (var i = 0; i < w4; i++) {
        if (x4 + i < maxX4) above |= aLevel[x4 + i] | aDc[x4 + i];
      }
      for (var i = 0; i < h4; i++) {
        if (y4 + i < maxY4) {
          left |= lLevel[y4 + i - leftBase] | lDc[y4 + i - leftBase];
        }
      }
      allZeroCtx = (above != 0 ? 1 : 0) + (left != 0 ? 1 : 0) + 7;
      if (bw * bh > w * h) allZeroCtx += 3;
    }
    final allZero = _sd.flag(_cdf.txbSkip, (txSzCtx * 13 + allZeroCtx) * 3);
    if (allZero) {
      if (plane == 0) {
        for (var j = 0; j < h4; j++) {
          if (y4 + j >= miRows) break;
          for (var i = 0; i < w4; i++) {
            if (x4 + i >= miCols) break;
            txTypes[(y4 + j) * miCols + x4 + i] = _dctDct;
          }
        }
      }
    } else {
      if (plane == 0) _transformType(x4, y4, txSz);
      _planeTxType = _computeTxType(plane, txSz, x4, y4);
      final txClass = _txClass(_planeTxType);
      final scan = _scanFor(txSz);
      final eobMultisize =
          (kTxWidthLog2[txSz] < 5 ? kTxWidthLog2[txSz] : 5) +
          (kTxHeightLog2[txSz] < 5 ? kTxHeightLog2[txSz] : 5) -
          4;
      final ctx2d = txClass == 0 ? 0 : 1;
      int eobPt;
      switch (eobMultisize) {
        case 0:
          eobPt = _sd.symbol(_cdf.eobPt16, (ptype * 2 + ctx2d) * 6, 5) + 1;
        case 1:
          eobPt = _sd.symbol(_cdf.eobPt32, (ptype * 2 + ctx2d) * 7, 6) + 1;
        case 2:
          eobPt = _sd.symbol(_cdf.eobPt64, (ptype * 2 + ctx2d) * 8, 7) + 1;
        case 3:
          eobPt = _sd.symbol(_cdf.eobPt128, (ptype * 2 + ctx2d) * 9, 8) + 1;
        case 4:
          eobPt = _sd.symbol(_cdf.eobPt256, (ptype * 2 + ctx2d) * 10, 9) + 1;
        case 5:
          eobPt = _sd.symbol(_cdf.eobPt512, ptype * 11, 10) + 1;
        default:
          eobPt = _sd.symbol(_cdf.eobPt1024, ptype * 12, 11) + 1;
      }
      eob = eobPt < 2 ? eobPt : (1 << (eobPt - 2)) + 1;
      var eobShift = eobPt - 3;
      if (eobShift >= 0) {
        final extra = _sd.flag(
          _cdf.eobExtra,
          ((txSzCtx * 2 + ptype) * 9 + eobPt - 3) * 3,
        );
        if (extra) eob += 1 << eobShift;
        final lim = eobPt - 2 > 0 ? eobPt - 2 : 0;
        for (var i = 1; i < lim; i++) {
          eobShift = lim - 1 - i;
          if (_sd.literal(1) != 0) eob += 1 << eobShift;
        }
      }
      final adjTxSz = kAdjustedTxSize[txSz];
      final bwl = kTxWidthLog2[adjTxSz];
      final width = 1 << bwl;
      final height = kTxHeight[adjTxSz];
      final baseCdfOff = (txSzCtx * 2 + ptype) * 42;
      final brTx = txSzCtx < 3 ? txSzCtx : 3;
      final brCdfOff = (brTx * 2 + ptype) * 21;
      final eobCdfOff = (txSzCtx * 2 + ptype) * 4;
      for (var c = eob - 1; c >= 0; c--) {
        final pos = scan[c];
        int level;
        if (c == eob - 1) {
          int ctx;
          if (c == 0) {
            ctx = 0;
          } else if (c <= (height << bwl) ~/ 8) {
            ctx = 1;
          } else if (c <= (height << bwl) ~/ 4) {
            ctx = 2;
          } else {
            ctx = 3;
          }
          level = _sd.symbol(_cdf.coeffBaseEob, (eobCdfOff + ctx) * 4, 3) + 1;
        } else {
          final ctx = _coeffBaseCtx(txSz, bwl, width, height, txClass, pos);
          level = _sd.symbol(_cdf.coeffBase, (baseCdfOff + ctx) * 5, 4);
        }
        if (level > 2) {
          final ctx = _coeffBrCtx(bwl, width, height, txClass, pos);
          for (var idx = 0; idx < 4; idx++) {
            final br = _sd.symbol(_cdf.coeffBr, (brCdfOff + ctx) * 5, 4);
            level += br;
            if (br < 3) break;
          }
        }
        quant[pos] = level;
      }
      for (var c = 0; c < eob; c++) {
        final pos = scan[c];
        var sign = 0;
        if (quant[pos] != 0) {
          if (c == 0) {
            var dcSign = 0;
            for (var k = 0; k < w4; k++) {
              if (x4 + k < maxX4) {
                final s = aDc[x4 + k];
                if (s == 1) {
                  dcSign--;
                } else if (s == 2) {
                  dcSign++;
                }
              }
            }
            for (var k = 0; k < h4; k++) {
              if (y4 + k < maxY4) {
                final s = lDc[y4 + k - leftBase];
                if (s == 1) {
                  dcSign--;
                } else if (s == 2) {
                  dcSign++;
                }
              }
            }
            final ctx = dcSign < 0
                ? 1
                : dcSign > 0
                ? 2
                : 0;
            sign = _sd.symbol(_cdf.dcSign, (ptype * 3 + ctx) * 3, 2);
          } else {
            sign = _sd.literal(1);
          }
        }
        if (quant[pos] > 14) {
          var length = 0;
          var bit = 0;
          do {
            length++;
            bit = _sd.literal(1);
            if (length > 32) {
              throw const FormatException('AV1: invalid golomb code');
            }
          } while (bit == 0);
          var x = 1;
          for (var i = length - 2; i >= 0; i--) {
            x = (x << 1) | _sd.literal(1);
          }
          quant[pos] = x + 14;
        }
        if (pos == 0 && quant[pos] > 0) dcCategory = sign != 0 ? 1 : 2;
        quant[pos] = quant[pos] & 0xFFFFF;
        culLevel += quant[pos];
        if (sign != 0) quant[pos] = -quant[pos];
      }
      if (culLevel > 63) culLevel = 63;
    }
    for (var i = 0; i < w4; i++) {
      aLevel[x4 + i] = culLevel;
      aDc[x4 + i] = dcCategory;
    }
    for (var i = 0; i < h4; i++) {
      lLevel[y4 + i - leftBase] = culLevel;
      lDc[y4 + i - leftBase] = dcCategory;
    }
    return eob;
  }

  int _coeffBaseCtx(
    int txSz,
    int bwl,
    int width,
    int height,
    int txClass,
    int pos,
  ) {
    final row = pos >> bwl;
    final col = pos - (row << bwl);
    var mag = 0;
    final q = _quant;
    final off = txClass * 10;
    for (var idx = 0; idx < 5; idx++) {
      final refRow = row + kSigRefDiffOffset[off + idx * 2];
      final refCol = col + kSigRefDiffOffset[off + idx * 2 + 1];
      if (refRow >= 0 && refCol >= 0 && refRow < height && refCol < width) {
        final v = q[(refRow << bwl) + refCol].abs();
        mag += v < 3 ? v : 3;
      }
    }
    var ctx = (mag + 1) >> 1;
    if (ctx > 4) ctx = 4;
    if (txClass == 0) {
      if (row == 0 && col == 0) return 0;
      return ctx +
          kCoeffBaseCtxOffset[txSz * 25 +
              (row < 4 ? row : 4) * 5 +
              (col < 4 ? col : 4)];
    }
    final idx = txClass == 2 ? row : col;
    return ctx + kCoeffBasePosCtxOffset[idx < 2 ? idx : 2];
  }

  static const _magRefOffset = [
    0, 1, 1, 0, 1, 1, //
    0, 1, 1, 0, 0, 2, //
    0, 1, 1, 0, 2, 0, //
  ];

  int _coeffBrCtx(int bwl, int txw, int txh, int txClass, int pos) {
    final row = pos >> bwl;
    final col = pos - (row << bwl);
    var mag = 0;
    final q = _quant;
    for (var idx = 0; idx < 3; idx++) {
      final refRow = row + _magRefOffset[txClass * 6 + idx * 2];
      final refCol = col + _magRefOffset[txClass * 6 + idx * 2 + 1];
      if (refRow >= 0 && refCol >= 0 && refRow < txh && refCol < (1 << bwl)) {
        final v = q[refRow * txw + refCol];
        mag += v < 15 ? v : 15;
      }
    }
    mag = (mag + 1) >> 1;
    if (mag > 6) mag = 6;
    if (pos == 0) return mag;
    if (txClass == 0) {
      return (row < 2 && col < 2) ? mag + 7 : mag + 14;
    }
    if (txClass == 1) return col == 0 ? mag + 7 : mag + 14;
    return row == 0 ? mag + 7 : mag + 14;
  }

  // ---------------------------------------------------------------------
  // Reconstruction.

  int _dcQ(int b) => kDcQlookup[((bitDepth - 8) >> 1) * 256 + b.clamp(0, 255)];
  int _acQ(int b) => kAcQlookup[((bitDepth - 8) >> 1) * 256 + b.clamp(0, 255)];

  void _reconstruct(int plane, int x, int y, int txSz) {
    var dqDenom = 1;
    if (txSz == _tx32x32 ||
        txSz == _tx16x32 ||
        txSz == _tx32x16 ||
        txSz == _tx16x64 ||
        txSz == _tx64x16) {
      dqDenom = 2;
    } else if (txSz == _tx64x64 || txSz == 11 || txSz == 12) {
      dqDenom = 4;
    }
    final log2W = kTxWidthLog2[txSz];
    final log2H = kTxHeightLog2[txSz];
    final w = 1 << log2W;
    final h = 1 << log2H;
    final tw = w < 32 ? w : 32;
    final th = h < 32 ? h : 32;
    final t = _planeTxType;
    final flipUD = t == 4 || t == 8 || t == _vFlipadst || t == 6;
    final flipLR = t == 5 || t == 7 || t == _hFlipadst || t == 6;
    final qindex = fh.getQIndex(false, _segmentId, _currentQIndex);
    int dcQ;
    int acQ;
    if (plane == 0) {
      dcQ = _dcQ(qindex + fh.deltaQYDc);
      acQ = _acQ(qindex);
    } else if (plane == 1) {
      dcQ = _dcQ(qindex + fh.deltaQUDc);
      acQ = _acQ(qindex + fh.deltaQUAc);
    } else {
      dcQ = _dcQ(qindex + fh.deltaQVDc);
      acQ = _acQ(qindex + fh.deltaQVAc);
    }
    final qmLevel = fh.usingQmatrix ? fh.segQmLevel[plane][_segmentId] : 15;
    final useQm = fh.usingQmatrix && t < _idtx && qmLevel < 15;
    final qm = useQm ? _quantizerMatrix : null;
    final qmBase = useQm
        ? (qmLevel * 2 + (plane > 0 ? 1 : 0)) * 3344 + kQmOffset[txSz]
        : 0;
    final maxV = (1 << (7 + bitDepth)) - 1;
    final minV = -(1 << (7 + bitDepth));
    final dq = _dequant;
    for (var i = 0; i < th; i++) {
      for (var j = 0; j < tw; j++) {
        final qv = _quant[i * tw + j];
        if (qv == 0) {
          dq[i * 64 + j] = 0;
          continue;
        }
        var q = (i == 0 && j == 0) ? dcQ : acQ;
        if (qm != null) {
          q = (q * qm[qmBase + i * tw + j] + 16) >> 5;
        }
        final v = qv * q;
        var dq2 = (v.abs() & 0xFFFFFF) ~/ dqDenom;
        if (v < 0) dq2 = -dq2;
        if (dq2 < minV) dq2 = minV;
        if (dq2 > maxV) dq2 = maxV;
        dq[i * 64 + j] = dq2;
      }
    }
    _itx.inverse2d(dq, txSz, t, bitDepth, lossless: _lossless);
    final res = _itx.residual;
    final p = planes[plane];
    final stride = planeStride[plane];
    for (var i = 0; i < h; i++) {
      final yy = flipUD ? h - i - 1 : i;
      for (var j = 0; j < w; j++) {
        final xx = flipLR ? w - j - 1 : j;
        final idx = (y + yy) * stride + x + xx;
        p[idx] = _clip1(p[idx] + res[i * 64 + j]);
      }
    }
  }

  // ---------------------------------------------------------------------
  // Intra prediction.

  // AboveRow / LeftCol with indices -16..; offset 16.
  final Int32List _aboveRow = Int32List(288 + 32);
  final Int32List _leftCol = Int32List(288 + 32);
  static const _edgeOff = 16;
  final Int32List _pred = Int32List(64 * 64);
  final Int32List _edgeTmp = Int32List(288 + 32);

  void _predictPalette(
    int plane,
    int startX,
    int startY,
    int x,
    int y,
    int txSz,
  ) {
    final w = kTxWidth[txSz];
    final h = kTxHeight[txSz];
    final palette = plane == 0
        ? _paletteY
        : plane == 1
        ? _paletteU
        : _paletteV;
    final map = plane == 0 ? _colorMapY : _colorMapUV;
    final p = planes[plane];
    final stride = planeStride[plane];
    for (var i = 0; i < h; i++) {
      for (var j = 0; j < w; j++) {
        p[(startY + i) * stride + startX + j] =
            palette[map[(y * 4 + i) * 64 + x * 4 + j]];
      }
    }
  }

  void _predictChromaFromLuma(int plane, int startX, int startY, int txSz) {
    final w = kTxWidth[txSz];
    final h = kTxHeight[txSz];
    final alpha = plane == 1 ? _cflAlphaU : _cflAlphaV;
    final luma = planes[0];
    final ls = planeStride[0];
    final l = _pred;
    var lumaAvg = 0;
    for (var i = 0; i < h; i++) {
      var lumaY = (startY + i) << subY;
      final limY = _maxLumaH - (1 << subY);
      if (lumaY > limY) lumaY = limY;
      for (var j = 0; j < w; j++) {
        var lumaX = (startX + j) << subX;
        final limX = _maxLumaW - (1 << subX);
        if (lumaX > limX) lumaX = limX;
        var t = 0;
        for (var dy = 0; dy <= subY; dy++) {
          for (var dx = 0; dx <= subX; dx++) {
            t += luma[(lumaY + dy) * ls + lumaX + dx];
          }
        }
        final v = t << (3 - subX - subY);
        l[i * 64 + j] = v;
        lumaAvg += v;
      }
    }
    final sh = kTxWidthLog2[txSz] + kTxHeightLog2[txSz];
    lumaAvg = (lumaAvg + (1 << (sh - 1))) >> sh;
    final p = planes[plane];
    final stride = planeStride[plane];
    for (var i = 0; i < h; i++) {
      for (var j = 0; j < w; j++) {
        final idx = (startY + i) * stride + startX + j;
        final dc = p[idx];
        final m = alpha * (l[i * 64 + j] - lumaAvg);
        final scaled = m >= 0 ? (m + 32) >> 6 : -((-m + 32) >> 6);
        p[idx] = _clip1(dc + scaled);
      }
    }
  }

  bool _isSmooth(int row, int col, int plane) {
    final i = row * miCols + col;
    int mode;
    if (plane == 0) {
      mode = yModes[i];
    } else {
      if (isInters[i] != 0) return false;
      mode = uvModes[i];
    }
    return mode == _smoothPred || mode == _smoothVPred || mode == _smoothHPred;
  }

  int _getFilterType(int plane) {
    var aboveSmooth = false;
    var leftSmooth = false;
    if (plane == 0 ? _availU : _availUChroma) {
      var r = _miRow - 1;
      var c = _miCol;
      if (plane > 0) {
        if (subX == 1 && (_miCol & 1) == 0) c++;
        if (subY == 1 && (_miRow & 1) == 1) r--;
      }
      aboveSmooth = _isSmooth(r, c, plane);
    }
    if (plane == 0 ? _availL : _availLChroma) {
      var r = _miRow;
      var c = _miCol - 1;
      if (plane > 0) {
        if (subX == 1 && (_miCol & 1) == 1) c--;
        if (subY == 1 && (_miRow & 1) == 0) r++;
      }
      leftSmooth = _isSmooth(r, c, plane);
    }
    return (aboveSmooth || leftSmooth) ? 1 : 0;
  }

  static int _edgeFilterStrength(int w, int h, int filterType, int delta) {
    final d = delta.abs();
    final blkWh = w + h;
    var strength = 0;
    if (filterType == 0) {
      if (blkWh <= 8) {
        if (d >= 56) strength = 1;
      } else if (blkWh <= 12) {
        if (d >= 40) strength = 1;
      } else if (blkWh <= 16) {
        if (d >= 40) strength = 1;
      } else if (blkWh <= 24) {
        if (d >= 8) strength = 1;
        if (d >= 16) strength = 2;
        if (d >= 32) strength = 3;
      } else if (blkWh <= 32) {
        strength = 1;
        if (d >= 4) strength = 2;
        if (d >= 32) strength = 3;
      } else {
        strength = 3;
      }
    } else {
      if (blkWh <= 8) {
        if (d >= 40) strength = 1;
        if (d >= 64) strength = 2;
      } else if (blkWh <= 16) {
        if (d >= 20) strength = 1;
        if (d >= 48) strength = 2;
      } else if (blkWh <= 24) {
        if (d >= 4) strength = 3;
      } else {
        strength = 3;
      }
    }
    return strength;
  }

  static bool _useUpsample(int w, int h, int filterType, int delta) {
    final d = delta.abs();
    final blkWh = w + h;
    if (d <= 0 || d >= 40) return false;
    if (filterType == 0) return blkWh <= 16;
    return blkWh <= 8;
  }

  static const _intraEdgeKernel = [
    0, 4, 8, 4, 0, //
    0, 5, 6, 5, 0, //
    2, 4, 4, 4, 2, //
  ];

  void _edgeFilter(Int32List buf, int sz, int strength) {
    if (strength == 0) return;
    final edge = _edgeTmp;
    for (var i = 0; i < sz; i++) {
      edge[i] = buf[_edgeOff + i - 1];
    }
    for (var i = 1; i < sz; i++) {
      var s = 0;
      for (var j = 0; j < 5; j++) {
        var k = i - 2 + j;
        if (k < 0) k = 0;
        if (k > sz - 1) k = sz - 1;
        s += _intraEdgeKernel[(strength - 1) * 5 + j] * edge[k];
      }
      buf[_edgeOff + i - 1] = (s + 8) >> 4;
    }
  }

  void _edgeUpsample(Int32List buf, int numPx) {
    final dup = _edgeTmp;
    dup[0] = buf[_edgeOff - 1];
    for (var i = -1; i < numPx; i++) {
      dup[i + 2] = buf[_edgeOff + i];
    }
    dup[numPx + 2] = buf[_edgeOff + numPx - 1];
    buf[_edgeOff - 2] = dup[0];
    for (var i = 0; i < numPx; i++) {
      var s = -dup[i] + (9 * dup[i + 1]) + (9 * dup[i + 2]) - dup[i + 3];
      s = _clip1((s + 8) >> 4);
      buf[_edgeOff + 2 * i - 1] = s;
      buf[_edgeOff + 2 * i] = dup[i + 2];
    }
  }

  void _predictIntra(
    int plane,
    int x,
    int y,
    bool haveLeft,
    bool haveAbove,
    bool haveAboveRight,
    bool haveBelowLeft,
    int mode,
    int log2W,
    int log2H,
  ) {
    final w = 1 << log2W;
    final h = 1 << log2H;
    final sx = plane > 0 ? subX : 0;
    final sy = plane > 0 ? subY : 0;
    final maxX = ((miCols * 4) >> sx) - 1;
    final maxY = ((miRows * 4) >> sy) - 1;
    final cur = planes[plane];
    final stride = planeStride[plane];
    final above = _aboveRow;
    final left = _leftCol;
    const o = _edgeOff;
    final n = w + h;
    if (!haveAbove && haveLeft) {
      final v = cur[y * stride + x - 1];
      for (var i = 0; i < n; i++) {
        above[o + i] = v;
      }
    } else if (!haveAbove && !haveLeft) {
      final v = (1 << (bitDepth - 1)) - 1;
      for (var i = 0; i < n; i++) {
        above[o + i] = v;
      }
    } else {
      var aboveLimit = x + (haveAboveRight ? 2 * w : w) - 1;
      if (aboveLimit > maxX) aboveLimit = maxX;
      final rowBase = (y - 1) * stride;
      for (var i = 0; i < n; i++) {
        final xx = x + i < aboveLimit ? x + i : aboveLimit;
        above[o + i] = cur[rowBase + xx];
      }
    }
    if (!haveLeft && haveAbove) {
      final v = cur[(y - 1) * stride + x];
      for (var i = 0; i < n; i++) {
        left[o + i] = v;
      }
    } else if (!haveLeft && !haveAbove) {
      final v = (1 << (bitDepth - 1)) + 1;
      for (var i = 0; i < n; i++) {
        left[o + i] = v;
      }
    } else {
      var leftLimit = y + (haveBelowLeft ? 2 * h : h) - 1;
      if (leftLimit > maxY) leftLimit = maxY;
      for (var i = 0; i < n; i++) {
        final yy = y + i < leftLimit ? y + i : leftLimit;
        left[o + i] = cur[yy * stride + x - 1];
      }
    }
    int corner;
    if (haveAbove && haveLeft) {
      corner = cur[(y - 1) * stride + x - 1];
    } else if (haveAbove) {
      corner = cur[(y - 1) * stride + x];
    } else if (haveLeft) {
      corner = cur[y * stride + x - 1];
    } else {
      corner = 1 << (bitDepth - 1);
    }
    above[o - 1] = corner;
    left[o - 1] = corner;

    final pred = _pred;
    if (plane == 0 && _useFilterIntra) {
      _recursiveIntraPrediction(w, h);
    } else if (_isDirectional(mode)) {
      _directionalPrediction(
        plane,
        x,
        y,
        haveLeft,
        haveAbove,
        mode,
        w,
        h,
        maxX,
        maxY,
      );
    } else if (mode == _smoothPred) {
      final wx = _smWeights(log2W);
      final wy = _smWeights(log2H);
      for (var i = 0; i < h; i++) {
        for (var j = 0; j < w; j++) {
          final s =
              wy[i] * above[o + j] +
              (256 - wy[i]) * left[o + h - 1] +
              wx[j] * left[o + i] +
              (256 - wx[j]) * above[o + w - 1];
          pred[i * 64 + j] = (s + 256) >> 9;
        }
      }
    } else if (mode == _smoothVPred) {
      final wy = _smWeights(log2H);
      for (var i = 0; i < h; i++) {
        for (var j = 0; j < w; j++) {
          final s = wy[i] * above[o + j] + (256 - wy[i]) * left[o + h - 1];
          pred[i * 64 + j] = (s + 128) >> 8;
        }
      }
    } else if (mode == _smoothHPred) {
      final wx = _smWeights(log2W);
      for (var i = 0; i < h; i++) {
        for (var j = 0; j < w; j++) {
          final s = wx[j] * left[o + i] + (256 - wx[j]) * above[o + w - 1];
          pred[i * 64 + j] = (s + 128) >> 8;
        }
      }
    } else if (mode == _dcPred) {
      int avg;
      if (haveLeft && haveAbove) {
        var sum = 0;
        for (var k = 0; k < h; k++) {
          sum += left[o + k];
        }
        for (var k = 0; k < w; k++) {
          sum += above[o + k];
        }
        sum += (w + h) >> 1;
        avg = sum ~/ (w + h);
      } else if (haveLeft) {
        var sum = 0;
        for (var k = 0; k < h; k++) {
          sum += left[o + k];
        }
        avg = _clip1((sum + (h >> 1)) >> log2H);
      } else if (haveAbove) {
        var sum = 0;
        for (var k = 0; k < w; k++) {
          sum += above[o + k];
        }
        avg = _clip1((sum + (w >> 1)) >> log2W);
      } else {
        avg = 1 << (bitDepth - 1);
      }
      for (var i = 0; i < h; i++) {
        for (var j = 0; j < w; j++) {
          pred[i * 64 + j] = avg;
        }
      }
    } else {
      // PAETH_PRED
      final tl = above[o - 1];
      for (var i = 0; i < h; i++) {
        for (var j = 0; j < w; j++) {
          final base = above[o + j] + left[o + i] - tl;
          final pLeft = (base - left[o + i]).abs();
          final pTop = (base - above[o + j]).abs();
          final pTopLeft = (base - tl).abs();
          if (pLeft <= pTop && pLeft <= pTopLeft) {
            pred[i * 64 + j] = left[o + i];
          } else if (pTop <= pTopLeft) {
            pred[i * 64 + j] = above[o + j];
          } else {
            pred[i * 64 + j] = tl;
          }
        }
      }
    }
    for (var i = 0; i < h; i++) {
      final rowBase = (y + i) * stride + x;
      for (var j = 0; j < w; j++) {
        cur[rowBase + j] = pred[i * 64 + j];
      }
    }
  }

  static List<int> _smWeights(int log2) => switch (log2) {
    2 => kSmWeightsTx4x4,
    3 => kSmWeightsTx8x8,
    4 => kSmWeightsTx16x16,
    5 => kSmWeightsTx32x32,
    _ => kSmWeightsTx64x64,
  };

  void _recursiveIntraPrediction(int w, int h) {
    final w4 = w >> 2;
    final h2 = h >> 1;
    final above = _aboveRow;
    final left = _leftCol;
    const o = _edgeOff;
    final pred = _pred;
    final p = List<int>.filled(7, 0);
    for (var i2 = 0; i2 < h2; i2++) {
      for (var j4 = 0; j4 < w4; j4++) {
        for (var i = 0; i < 7; i++) {
          if (i < 5) {
            if (i2 == 0) {
              p[i] = above[o + (j4 << 2) + i - 1];
            } else if (j4 == 0 && i == 0) {
              p[i] = left[o + (i2 << 1) - 1];
            } else {
              p[i] = pred[((i2 << 1) - 1) * 64 + (j4 << 2) + i - 1];
            }
          } else {
            if (j4 == 0) {
              p[i] = left[o + (i2 << 1) + i - 5];
            } else {
              p[i] = pred[((i2 << 1) + i - 5) * 64 + (j4 << 2) - 1];
            }
          }
        }
        for (var i1 = 0; i1 < 2; i1++) {
          for (var j1 = 0; j1 < 4; j1++) {
            var pr = 0;
            for (var i = 0; i < 7; i++) {
              pr +=
                  kIntraFilterTaps[(_filterIntraMode * 8 + (i1 << 2) + j1) * 7 +
                      i] *
                  p[i];
            }
            final r = pr >= 0 ? (pr + 8) >> 4 : -((-pr + 8) >> 4);
            pred[((i2 << 1) + i1) * 64 + (j4 << 2) + j1] = _clip1(r);
          }
        }
      }
    }
  }

  void _directionalPrediction(
    int plane,
    int x,
    int y,
    bool haveLeft,
    bool haveAbove,
    int mode,
    int w,
    int h,
    int maxX,
    int maxY,
  ) {
    final above = _aboveRow;
    final left = _leftCol;
    const o = _edgeOff;
    final pred = _pred;
    final angleDelta = plane == 0 ? _angleDeltaY : _angleDeltaUV;
    final pAngle = kModeToAngle[mode] + angleDelta * 3;
    var upsampleAbove = 0;
    var upsampleLeft = 0;
    if (seq.enableIntraEdgeFilter) {
      if (pAngle != 90 && pAngle != 180) {
        if (pAngle > 90 && pAngle < 180 && (w + h) >= 24) {
          final s = left[o] * 5 + above[o - 1] * 6 + above[o] * 5;
          final v = (s + 8) >> 4;
          left[o - 1] = v;
          above[o - 1] = v;
        }
        final filterType = _getFilterType(plane);
        if (haveAbove) {
          final strength = _edgeFilterStrength(w, h, filterType, pAngle - 90);
          final numPx =
              (w < maxX - x + 1 ? w : maxX - x + 1) + (pAngle < 90 ? h : 0) + 1;
          _edgeFilter(above, numPx, strength);
        }
        if (haveLeft) {
          final strength = _edgeFilterStrength(w, h, filterType, pAngle - 180);
          final numPx =
              (h < maxY - y + 1 ? h : maxY - y + 1) +
              (pAngle > 180 ? w : 0) +
              1;
          _edgeFilter(left, numPx, strength);
        }
      }
      final filterType = _getFilterType(plane);
      if (_useUpsample(w, h, filterType, pAngle - 90)) {
        upsampleAbove = 1;
        _edgeUpsample(above, w + (pAngle < 90 ? h : 0));
      }
      if (_useUpsample(w, h, filterType, pAngle - 180)) {
        upsampleLeft = 1;
        _edgeUpsample(left, h + (pAngle > 180 ? w : 0));
      }
    }
    var dx = 0;
    var dy = 0;
    if (pAngle < 90) {
      dx = kDrIntraDerivative[pAngle];
    } else if (pAngle > 90 && pAngle < 180) {
      dx = kDrIntraDerivative[180 - pAngle];
    }
    if (pAngle > 90 && pAngle < 180) {
      dy = kDrIntraDerivative[pAngle - 90];
    } else if (pAngle > 180) {
      dy = kDrIntraDerivative[270 - pAngle];
    }
    if (pAngle < 90) {
      final maxBaseX = (w + h - 1) << upsampleAbove;
      for (var i = 0; i < h; i++) {
        final idx = (i + 1) * dx;
        final shift = ((idx << upsampleAbove) >> 1) & 0x1F;
        for (var j = 0; j < w; j++) {
          final base = (idx >> (6 - upsampleAbove)) + (j << upsampleAbove);
          if (base < maxBaseX) {
            pred[i * 64 + j] =
                (above[o + base] * (32 - shift) +
                    above[o + base + 1] * shift +
                    16) >>
                5;
          } else {
            pred[i * 64 + j] = above[o + maxBaseX];
          }
        }
      }
    } else if (pAngle > 90 && pAngle < 180) {
      for (var i = 0; i < h; i++) {
        for (var j = 0; j < w; j++) {
          final idx = (j << 6) - (i + 1) * dx;
          final base = idx >> (6 - upsampleAbove);
          if (base >= -(1 << upsampleAbove)) {
            final shift = ((idx << upsampleAbove) >> 1) & 0x1F;
            pred[i * 64 + j] =
                (above[o + base] * (32 - shift) +
                    above[o + base + 1] * shift +
                    16) >>
                5;
          } else {
            final idx2 = (i << 6) - (j + 1) * dy;
            final base2 = idx2 >> (6 - upsampleLeft);
            final shift2 = ((idx2 << upsampleLeft) >> 1) & 0x1F;
            pred[i * 64 + j] =
                (left[o + base2] * (32 - shift2) +
                    left[o + base2 + 1] * shift2 +
                    16) >>
                5;
          }
        }
      }
    } else if (pAngle > 180) {
      for (var j = 0; j < w; j++) {
        final idx = (j + 1) * dy;
        final shift = ((idx << upsampleLeft) >> 1) & 0x1F;
        for (var i = 0; i < h; i++) {
          final base = (idx >> (6 - upsampleLeft)) + (i << upsampleLeft);
          pred[i * 64 + j] =
              (left[o + base] * (32 - shift) +
                  left[o + base + 1] * shift +
                  16) >>
              5;
        }
      }
    } else if (pAngle == 90) {
      for (var i = 0; i < h; i++) {
        for (var j = 0; j < w; j++) {
          pred[i * 64 + j] = above[o + j];
        }
      }
    } else {
      for (var i = 0; i < h; i++) {
        for (var j = 0; j < w; j++) {
          pred[i * 64 + j] = left[o + i];
        }
      }
    }
  }

  // ---------------------------------------------------------------------
  // Loop filter (spec 7.14).

  void loopFilter() {
    if (fh.loopFilterLevel[0] == 0 && fh.loopFilterLevel[1] == 0) return;
    for (var plane = 0; plane < numPlanes; plane++) {
      if (plane == 0 || fh.loopFilterLevel[1 + plane] != 0) {
        for (var pass = 0; pass < 2; pass++) {
          final rowStep = plane == 0 ? 1 : (1 << subY);
          final colStep = plane == 0 ? 1 : (1 << subX);
          for (var row = 0; row < miRows; row += rowStep) {
            for (var col = 0; col < miCols; col += colStep) {
              _edgeLoopFilter(plane, pass, row, col);
            }
          }
        }
      }
    }
  }

  void _edgeLoopFilter(int plane, int pass, int row0, int col0) {
    var row = row0;
    var col = col0;
    final sx = plane == 0 ? 0 : subX;
    final sy = plane == 0 ? 0 : subY;
    final dx = pass == 0 ? 1 : 0;
    final dy = pass == 0 ? 0 : 1;
    final x = col * 4;
    final y = row * 4;
    row |= sy;
    col |= sx;
    if (x >= fh.frameWidth || y >= fh.frameHeight) return;
    if (pass == 0 && x == 0) return;
    if (pass == 1 && y == 0) return;
    final xP = x >> sx;
    final yP = y >> sy;
    final prevRow = row - (dy << sy);
    final prevCol = col - (dx << sx);
    final lf = lfTxSizes[plane];
    final lfStride = lfTxStride[plane];
    final txSz = lf[(row >> sy) * lfStride + (col >> sx)];
    final prevTxSz = lf[(prevRow >> sy) * lfStride + (prevCol >> sx)];
    // isIntra is always 1 in intra frames, so applyFilter == isTxEdge.
    final isTxEdge = pass == 0
        ? xP % kTxWidth[txSz] == 0
        : yP % kTxHeight[txSz] == 0;
    if (!isTxEdge) return;
    final baseSize = pass == 0
        ? (kTxWidth[prevTxSz] < kTxWidth[txSz]
              ? kTxWidth[prevTxSz]
              : kTxWidth[txSz])
        : (kTxHeight[prevTxSz] < kTxHeight[txSz]
              ? kTxHeight[prevTxSz]
              : kTxHeight[txSz]);
    final filterSize = plane == 0
        ? (baseSize < 16 ? baseSize : 16)
        : (baseSize < 8 ? baseSize : 8);
    var lvl = _filterLevel(row, col, plane, pass);
    if (lvl == 0) lvl = _filterLevel(prevRow, prevCol, plane, pass);
    if (lvl == 0) return;
    final sharp = fh.loopFilterSharpness;
    final shift = sharp > 4
        ? 2
        : sharp > 0
        ? 1
        : 0;
    int limit;
    if (sharp > 0) {
      limit = (lvl >> shift).clamp(1, 9 - sharp);
    } else {
      limit = lvl >> shift;
      if (limit < 1) limit = 1;
    }
    final blimit = 2 * (lvl + 2) + limit;
    final thresh = lvl >> 4;
    for (var i = 0; i < 4; i++) {
      _sampleFilter(
        xP + dy * i,
        yP + dx * i,
        plane,
        limit,
        blimit,
        thresh,
        dx,
        dy,
        filterSize,
      );
    }
  }

  int _filterLevel(int row, int col, int plane, int pass) {
    final mi = row * miCols + col;
    final segment = segmentIds[mi];
    final deltaLF = fh.deltaLfMulti
        ? deltaLfs[mi * 4 + (plane == 0 ? pass : plane + 1)]
        : deltaLfs[mi * 4];
    final i = plane == 0 ? pass : plane + 1;
    final baseFilterLevel = (deltaLF + fh.loopFilterLevel[i]).clamp(0, 63);
    var lvlSeg = baseFilterLevel;
    final feature = 1 + i;
    if (fh.segFeatureActiveIdx(segment, feature)) {
      lvlSeg = (fh.featureData[segment][feature] + lvlSeg).clamp(0, 63);
    }
    if (fh.loopFilterDeltaEnabled) {
      final nShift = lvlSeg >> 5;
      lvlSeg += fh.loopFilterRefDeltas[0] << nShift;
      lvlSeg = lvlSeg.clamp(0, 63);
    }
    return lvlSeg;
  }

  final Int32List _f = Int32List(16);

  void _sampleFilter(
    int x,
    int y,
    int plane,
    int limit,
    int blimit,
    int thresh,
    int dx,
    int dy,
    int filterSize,
  ) {
    final cur = planes[plane];
    final stride = planeStride[plane];
    final step = dy * stride + dx;
    final c = y * stride + x;
    final q0 = cur[c];
    final q1 = cur[c + step];
    final q2 = cur[c + 2 * step];
    final q3 = cur[c + 3 * step];
    final p0 = cur[c - step];
    final p1 = cur[c - 2 * step];
    final p2 = cur[c - 3 * step];
    final p3 = cur[c - 4 * step];
    final bd8 = bitDepth - 8;
    final threshBd = thresh << bd8;
    final hevMask = (p1 - p0).abs() > threshBd || (q1 - q0).abs() > threshBd;
    int filterLen;
    if (filterSize == 4) {
      filterLen = 4;
    } else if (plane != 0) {
      filterLen = 6;
    } else if (filterSize == 8) {
      filterLen = 8;
    } else {
      filterLen = 16;
    }
    final limitBd = limit << bd8;
    final blimitBd = blimit << bd8;
    var mask =
        (p1 - p0).abs() > limitBd ||
        (q1 - q0).abs() > limitBd ||
        (p0 - q0).abs() * 2 + (p1 - q1).abs() ~/ 2 > blimitBd;
    if (filterLen >= 6) {
      mask = mask || (p2 - p1).abs() > limitBd || (q2 - q1).abs() > limitBd;
    }
    if (filterLen >= 8) {
      mask = mask || (p3 - p2).abs() > limitBd || (q3 - q2).abs() > limitBd;
    }
    if (mask) return;
    final thresholdBd = 1 << bd8;
    var flatMask = false;
    if (filterSize >= 8) {
      var m =
          (p1 - p0).abs() > thresholdBd ||
          (q1 - q0).abs() > thresholdBd ||
          (p2 - p0).abs() > thresholdBd ||
          (q2 - q0).abs() > thresholdBd;
      if (filterLen >= 8) {
        m = m || (p3 - p0).abs() > thresholdBd || (q3 - q0).abs() > thresholdBd;
      }
      flatMask = !m;
    }
    var flatMask2 = false;
    if (filterSize >= 16) {
      final q4 = cur[c + 4 * step];
      final q5 = cur[c + 5 * step];
      final q6 = cur[c + 6 * step];
      final p4 = cur[c - 5 * step];
      final p5 = cur[c - 6 * step];
      final p6 = cur[c - 7 * step];
      final m =
          (p6 - p0).abs() > thresholdBd ||
          (q6 - q0).abs() > thresholdBd ||
          (p5 - p0).abs() > thresholdBd ||
          (q5 - q0).abs() > thresholdBd ||
          (p4 - p0).abs() > thresholdBd ||
          (q4 - q0).abs() > thresholdBd;
      flatMask2 = !m;
    }
    if (filterSize == 4 || !flatMask) {
      _narrowFilter(cur, c, step, hevMask);
    } else if (filterSize == 8 || !flatMask2) {
      _wideFilter(cur, c, step, plane, 3);
    } else {
      _wideFilter(cur, c, step, plane, 4);
    }
  }

  int _f4clamp(int v) {
    final lo = -(1 << (bitDepth - 1));
    final hi = (1 << (bitDepth - 1)) - 1;
    return v < lo
        ? lo
        : v > hi
        ? hi
        : v;
  }

  void _narrowFilter(Uint16List cur, int c, int step, bool hevMask) {
    final off = 0x80 << (bitDepth - 8);
    final ps1 = cur[c - 2 * step] - off;
    final ps0 = cur[c - step] - off;
    final qs0 = cur[c] - off;
    final qs1 = cur[c + step] - off;
    var filter = hevMask ? _f4clamp(ps1 - qs1) : 0;
    filter = _f4clamp(filter + 3 * (qs0 - ps0));
    final filter1 = _f4clamp(filter + 4) >> 3;
    final filter2 = _f4clamp(filter + 3) >> 3;
    cur[c] = _f4clamp(qs0 - filter1) + off;
    cur[c - step] = _f4clamp(ps0 + filter2) + off;
    if (!hevMask) {
      final f = (filter1 + 1) >> 1;
      cur[c + step] = _f4clamp(qs1 - f) + off;
      cur[c - 2 * step] = _f4clamp(ps1 + f) + off;
    }
  }

  void _wideFilter(Uint16List cur, int c, int step, int plane, int log2Size) {
    int n;
    if (log2Size == 4) {
      n = 6;
    } else if (plane == 0) {
      n = 3;
    } else {
      n = 2;
    }
    final n2 = (log2Size == 3 && plane == 0) ? 0 : 1;
    final f = _f;
    for (var i = -n; i < n; i++) {
      var t = 0;
      for (var j = -n; j <= n; j++) {
        var p = i + j;
        if (p < -(n + 1)) p = -(n + 1);
        if (p > n) p = n;
        final tap = j.abs() <= n2 ? 2 : 1;
        t += cur[c + p * step] * tap;
      }
      f[i + n] = (t + (1 << (log2Size - 1))) >> log2Size;
    }
    for (var i = -n; i < n; i++) {
      cur[c + i * step] = f[i + n];
    }
  }
}
