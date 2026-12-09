// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

/// Context index offsets into the CABAC state array (I slices only).
@internal
abstract final class HevcCtx {
  static const saoMerge = 0;
  static const saoType = 1;
  static const splitCu = 2; // 3
  static const transquantBypass = 5;
  static const partMode = 6;
  static const prevIntraLuma = 7;
  static const intraChroma = 8;
  static const splitTransform = 9; // 3
  static const cbfLuma = 12; // 2
  static const cbfChroma = 14; // 5
  static const cuQpDelta = 19; // 2
  static const chromaQpOffsetFlag = 21;
  static const chromaQpOffsetIdx = 22;
  static const transformSkip = 23; // 2 (luma, chroma)
  static const lastX = 25; // 18
  static const lastY = 43; // 18
  static const codedSubBlock = 61; // 4
  static const sig = 65; // 44
  static const greater1 = 109; // 24
  static const greater2 = 133; // 6
  static const resScaleAbs = 139; // 8
  static const resScaleSign = 147; // 2
  static const count = 149;

  /// initType 0 init values (Tables 9-5..9-37).
  static final Uint8List initValues = () {
    final v = Uint8List(count);
    void set(int at, List<int> vals) => v.setAll(at, vals);
    set(saoMerge, [153]);
    set(saoType, [200]);
    set(splitCu, [139, 141, 157]);
    set(transquantBypass, [154]);
    set(partMode, [184]);
    set(prevIntraLuma, [184]);
    set(intraChroma, [63]);
    set(splitTransform, [153, 138, 138]);
    set(cbfLuma, [111, 141]);
    set(cbfChroma, [94, 138, 182, 154, 154]);
    set(cuQpDelta, [154, 154]);
    set(chromaQpOffsetFlag, [154]);
    set(chromaQpOffsetIdx, [154]);
    set(transformSkip, [139, 139]);
    const last = [
      110, 110, 124, 125, 140, 153, 125, 127, 140, 109, 111, 143, 127, //
      111, 79, 108, 123, 63,
    ];
    set(lastX, last);
    set(lastY, last);
    set(codedSubBlock, [91, 171, 134, 141]);
    set(sig, [
      111, 111, 125, 110, 110, 94, 124, 108, 124, 107, 125, 141, 179, 153, //
      125, 107, 125, 141, 179, 153, 125, 107, 125, 141, 179, 153, 125, 140,
      139, 182, 182, 152, 136, 152, 136, 153, 136, 139, 111, 136, 139, 111,
      141, 111,
    ]);
    set(greater1, [
      140, 92, 137, 138, 140, 152, 138, 139, 153, 74, 149, 92, 139, 107, //
      122, 152, 140, 179, 166, 182, 140, 227, 122, 197,
    ]);
    set(greater2, [138, 153, 136, 167, 152, 152]);
    set(resScaleAbs, List.filled(8, 154));
    set(resScaleSign, [154, 154]);
    return v;
  }();
}

const _rangeTabLps = [
  128, 176, 208, 240, 128, 167, 197, 227, 128, 158, 187, 216, 123, 150, //
  178, 205, 116, 142, 169, 195, 111, 135, 160, 185, 105, 128, 152, 175,
  100, 122, 144, 166, 95, 116, 137, 158, 90, 110, 130, 150, 85, 104, 123,
  142, 81, 99, 117, 135, 77, 94, 111, 128, 73, 89, 105, 122, 69, 85, 100,
  116, 66, 80, 95, 110, 62, 76, 90, 104, 59, 72, 86, 99, 56, 69, 81, 94,
  53, 65, 77, 89, 51, 62, 73, 85, 48, 59, 69, 80, 46, 56, 66, 76, 43, 53,
  63, 72, 41, 50, 59, 69, 39, 48, 56, 65, 37, 45, 54, 62, 35, 43, 51, 59,
  33, 41, 48, 56, 32, 39, 46, 53, 30, 37, 43, 50, 29, 35, 41, 48, 27, 33,
  39, 45, 26, 31, 37, 43, 24, 30, 35, 41, 23, 28, 33, 39, 22, 27, 32, 37,
  21, 26, 30, 35, 20, 24, 29, 33, 19, 23, 27, 31, 18, 22, 26, 30, 17, 21,
  25, 28, 16, 20, 23, 27, 15, 19, 22, 25, 14, 18, 21, 24, 14, 17, 20, 23,
  13, 16, 19, 22, 12, 15, 18, 21, 12, 14, 17, 20, 11, 14, 16, 19, 11, 13,
  15, 18, 10, 12, 15, 17, 10, 12, 14, 16, 9, 11, 13, 15, 9, 11, 12, 14, 8,
  10, 12, 14, 8, 9, 11, 13, 7, 9, 11, 12, 7, 9, 10, 12, 7, 8, 10, 11, 6, 8,
  9, 11, 6, 7, 9, 10, 6, 7, 8, 9, 2, 2, 2, 2,
];

const _transIdxLps = [
  0, 0, 1, 2, 2, 4, 4, 5, 6, 7, 8, 9, 9, 11, 11, 12, 13, 13, 15, 15, 16, //
  16, 18, 18, 19, 19, 21, 21, 22, 22, 23, 24, 24, 25, 26, 26, 27, 27, 28,
  29, 29, 30, 30, 30, 31, 32, 32, 33, 33, 33, 34, 34, 35, 35, 35, 36, 36,
  36, 37, 37, 37, 38, 38, 63,
];

/// CABAC arithmetic decoding engine (9.3.4.3), bit-exact spec form.
/// Context state is packed `pStateIdx << 1 | valMps`.
@internal
final class HevcCabac {
  HevcCabac(this.data);

  final Uint8List data;
  final Uint8List states = Uint8List(HevcCtx.count);

  /// Rice statistics (persistent_rice_adaptation).
  final Int32List statCoeff = Int32List(4);

  /// Bit position of the next unread bit.
  int pos = 0;
  int _range = 510;
  int _offset = 0;

  int _bit() {
    final byte = pos >> 3;
    if (byte > data.length + 1) {
      throw const FormatException('HEVC: truncated CABAC stream');
    }
    final v = byte < data.length ? (data[byte] >> (7 - (pos & 7))) & 1 : 0;
    pos++;
    return v;
  }

  /// Initializes the decoding engine at bit [bitPos].
  void start(int bitPos) {
    pos = bitPos;
    _range = 510;
    _offset = 0;
    for (var i = 0; i < 9; i++) {
      _offset = (_offset << 1) | _bit();
    }
  }

  /// Byte-aligned bit position after a terminating bin equal to 1.
  int get alignedPos => (pos + 7) & ~7;

  void initContexts(int sliceQp) {
    final qp = sliceQp.clamp(0, 51);
    final init = HevcCtx.initValues;
    for (var i = 0; i < HevcCtx.count; i++) {
      final v = init[i];
      final m = (v >> 4) * 5 - 45;
      final n = ((v & 15) << 3) - 16;
      final pre = (((m * qp) >> 4) + n).clamp(1, 126);
      states[i] = pre <= 63 ? (63 - pre) << 1 : ((pre - 64) << 1) | 1;
    }
    statCoeff.fillRange(0, 4, 0);
  }

  int decode(int ctx) {
    final s = states[ctx];
    final p = s >> 1;
    var mps = s & 1;
    final lps = _rangeTabLps[(p << 2) | ((_range >> 6) & 3)];
    _range -= lps;
    int bin;
    if (_offset >= _range) {
      bin = 1 - mps;
      _offset -= _range;
      _range = lps;
      if (p == 0) mps = 1 - mps;
      states[ctx] = (_transIdxLps[p] << 1) | mps;
    } else {
      bin = mps;
      states[ctx] = ((p < 62 ? p + 1 : p) << 1) | mps;
    }
    while (_range < 256) {
      _range <<= 1;
      _offset = (_offset << 1) | _bit();
    }
    return bin;
  }

  int bypass() {
    _offset = (_offset << 1) | _bit();
    if (_offset >= _range) {
      _offset -= _range;
      return 1;
    }
    return 0;
  }

  int bypassBits(int n) {
    var v = 0;
    for (var i = 0; i < n; i++) {
      v = (v << 1) | bypass();
    }
    return v;
  }

  int terminate() {
    _range -= 2;
    if (_offset >= _range) return 1;
    while (_range < 256) {
      _range <<= 1;
      _offset = (_offset << 1) | _bit();
    }
    return 0;
  }
}
