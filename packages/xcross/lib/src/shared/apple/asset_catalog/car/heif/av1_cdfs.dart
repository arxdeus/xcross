// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_tables.dart';

Uint16List _copy(List<int> src, [int start = 0, int? length]) =>
    Uint16List.fromList(src.sublist(start, start + (length ?? src.length)));

Uint16List _repeat(List<int> src, int times) {
  final out = Uint16List(src.length * times);
  for (var i = 0; i < times; i++) {
    out.setRange(i * src.length, (i + 1) * src.length, src);
  }
  return out;
}

/// The adaptive CDF arrays of one tile (spec 8.2.2, "Tile" prefixed
/// arrays), initialised from the default tables. Every CDF of N symbols
/// occupies N + 1 entries (the last one is the adaptation counter).
@internal
final class Av1Cdfs {
  Av1Cdfs(int baseQIdx) {
    final q = baseQIdx <= 20
        ? 0
        : baseQIdx <= 60
        ? 1
        : baseQIdx <= 120
        ? 2
        : 3;
    txbSkip = _qSlice(kDefaultTxbSkipCdf, q);
    eobPt16 = _qSlice(kDefaultEobPt16Cdf, q);
    eobPt32 = _qSlice(kDefaultEobPt32Cdf, q);
    eobPt64 = _qSlice(kDefaultEobPt64Cdf, q);
    eobPt128 = _qSlice(kDefaultEobPt128Cdf, q);
    eobPt256 = _qSlice(kDefaultEobPt256Cdf, q);
    eobPt512 = _qSlice(kDefaultEobPt512Cdf, q);
    eobPt1024 = _qSlice(kDefaultEobPt1024Cdf, q);
    eobExtra = _qSlice(kDefaultEobExtraCdf, q);
    dcSign = _qSlice(kDefaultDcSignCdf, q);
    coeffBaseEob = _qSlice(kDefaultCoeffBaseEobCdf, q);
    coeffBase = _qSlice(kDefaultCoeffBaseCdf, q);
    coeffBr = _qSlice(kDefaultCoeffBrCdf, q);
  }

  static Uint16List _qSlice(List<int> table, int q) {
    final n = table.length ~/ 4;
    return _copy(table, q * n, n);
  }

  final Uint16List intraFrameYMode = _copy(kDefaultIntraFrameYModeCdf);
  final Uint16List uvModeCflNotAllowed = _copy(kDefaultUvModeCflNotAllowedCdf);
  final Uint16List uvModeCflAllowed = _copy(kDefaultUvModeCflAllowedCdf);
  final Uint16List angleDelta = _copy(kDefaultAngleDeltaCdf);
  final Uint16List intrabc = _copy(kDefaultIntrabcCdf);
  final Uint16List partitionW8 = _copy(kDefaultPartitionW8Cdf);
  final Uint16List partitionW16 = _copy(kDefaultPartitionW16Cdf);
  final Uint16List partitionW32 = _copy(kDefaultPartitionW32Cdf);
  final Uint16List partitionW64 = _copy(kDefaultPartitionW64Cdf);
  final Uint16List partitionW128 = _copy(kDefaultPartitionW128Cdf);
  final Uint16List segmentId = _copy(kDefaultSegmentIdCdf);
  final Uint16List tx8x8 = _copy(kDefaultTx8x8Cdf);
  final Uint16List tx16x16 = _copy(kDefaultTx16x16Cdf);
  final Uint16List tx32x32 = _copy(kDefaultTx32x32Cdf);
  final Uint16List tx64x64 = _copy(kDefaultTx64x64Cdf);
  final Uint16List txfmSplit = _copy(kDefaultTxfmSplitCdf);
  final Uint16List filterIntraMode = _copy(kDefaultFilterIntraModeCdf);
  final Uint16List filterIntra = _copy(kDefaultFilterIntraCdf);
  final Uint16List skip = _copy(kDefaultSkipCdf);
  // MV CDFs for MvCtx == MV_INTRABC_CONTEXT, per comp where applicable.
  final Uint16List mvJoint = _copy(kDefaultMvJointCdf);
  final Uint16List mvClass = _copy(kDefaultMvClassCdf);
  final Uint16List mvClass0Fr = _copy(kDefaultMvClass0FrCdf);
  final Uint16List mvFr = _copy(kDefaultMvFrCdf);
  final Uint16List mvSign = _repeat(kDefaultMvSignCdf, 2);
  final Uint16List mvClass0Bit = _repeat(kDefaultMvClass0BitCdf, 2);
  final Uint16List mvClass0Hp = _repeat(kDefaultMvClass0HpCdf, 2);
  final Uint16List mvHp = _repeat(kDefaultMvHpCdf, 2);
  final Uint16List mvBit = _repeat(kDefaultMvBitCdf, 2);
  final Uint16List paletteYSize = _copy(kDefaultPaletteYSizeCdf);
  final Uint16List paletteUvSize = _copy(kDefaultPaletteUvSizeCdf);
  final List<Uint16List> paletteYColor = [
    _copy(kDefaultPaletteSize2YColorCdf),
    _copy(kDefaultPaletteSize3YColorCdf),
    _copy(kDefaultPaletteSize4YColorCdf),
    _copy(kDefaultPaletteSize5YColorCdf),
    _copy(kDefaultPaletteSize6YColorCdf),
    _copy(kDefaultPaletteSize7YColorCdf),
    _copy(kDefaultPaletteSize8YColorCdf),
  ];
  final List<Uint16List> paletteUvColor = [
    _copy(kDefaultPaletteSize2UvColorCdf),
    _copy(kDefaultPaletteSize3UvColorCdf),
    _copy(kDefaultPaletteSize4UvColorCdf),
    _copy(kDefaultPaletteSize5UvColorCdf),
    _copy(kDefaultPaletteSize6UvColorCdf),
    _copy(kDefaultPaletteSize7UvColorCdf),
    _copy(kDefaultPaletteSize8UvColorCdf),
  ];
  final Uint16List paletteYMode = _copy(kDefaultPaletteYModeCdf);
  final Uint16List paletteUvMode = _copy(kDefaultPaletteUvModeCdf);
  final Uint16List deltaQ = _copy(kDefaultDeltaQCdf);
  final Uint16List deltaLf = _copy(kDefaultDeltaLfCdf);
  final Uint16List deltaLfMulti = _repeat(kDefaultDeltaLfCdf, 4);
  final Uint16List intraTxSet1 = _copy(kDefaultIntraTxTypeSet1Cdf);
  final Uint16List intraTxSet2 = _copy(kDefaultIntraTxTypeSet2Cdf);
  final Uint16List interTxSet1 = _copy(kDefaultInterTxTypeSet1Cdf);
  final Uint16List interTxSet2 = _copy(kDefaultInterTxTypeSet2Cdf);
  final Uint16List interTxSet3 = _copy(kDefaultInterTxTypeSet3Cdf);
  final Uint16List cflSign = _copy(kDefaultCflSignCdf);
  final Uint16List cflAlpha = _copy(kDefaultCflAlphaCdf);
  final Uint16List useWiener = _copy(kDefaultUseWienerCdf);
  final Uint16List useSgrproj = _copy(kDefaultUseSgrprojCdf);
  final Uint16List restorationType = _copy(kDefaultRestorationTypeCdf);

  late final Uint16List txbSkip;
  late final Uint16List eobPt16;
  late final Uint16List eobPt32;
  late final Uint16List eobPt64;
  late final Uint16List eobPt128;
  late final Uint16List eobPt256;
  late final Uint16List eobPt512;
  late final Uint16List eobPt1024;
  late final Uint16List eobExtra;
  late final Uint16List dcSign;
  late final Uint16List coeffBaseEob;
  late final Uint16List coeffBase;
  late final Uint16List coeffBr;
}
