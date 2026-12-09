// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

/// One HEVC NAL unit with emulation prevention bytes removed.
@internal
final class HevcNal {
  HevcNal(this.type, this.layerId, this.rbsp);

  /// Parses a raw NAL unit (2-byte header + payload).
  factory HevcNal.parse(Uint8List nal) {
    if (nal.length < 2) {
      throw const FormatException('HEVC: truncated NAL unit header');
    }
    if ((nal[0] & 128) != 0 || (nal[1] & 7) == 0) {
      throw const FormatException('HEVC: invalid NAL header');
    }
    final type = (nal[0] >> 1) & 0x3f;
    final layerId = ((nal[0] & 1) << 5) | (nal[1] >> 3);
    return HevcNal(type, layerId, unescapeRbsp(nal, 2));
  }

  final int type;
  final int layerId;
  final Uint8List rbsp;

  /// Removes `00 00 03` emulation prevention bytes from [data] after [start].
  static Uint8List unescapeRbsp(Uint8List data, int start) {
    final out = Uint8List(data.length - start);
    var n = 0;
    var zeros = 0;
    for (var i = start; i < data.length; i++) {
      final b = data[i];
      if (zeros >= 2 && b == 3) {
        zeros = 0;
        continue;
      }
      out[n++] = b;
      zeros = b == 0 ? zeros + 1 : 0;
    }
    return Uint8List.sublistView(out, 0, n);
  }
}

/// MSB-first bit reader over an RBSP.
@internal
final class HevcBitReader {
  HevcBitReader(this.data, [this.pos = 0]);

  final Uint8List data;

  /// Bit position of the next unread bit.
  int pos;

  int get bitLength => data.length * 8;

  int bit() {
    final byte = pos >> 3;
    if (byte >= data.length) {
      throw const FormatException('HEVC: truncated RBSP');
    }
    final v = (data[byte] >> (7 - (pos & 7))) & 1;
    pos++;
    return v;
  }

  bool flag() => bit() == 1;

  int bits(int n) {
    var v = 0;
    for (var i = 0; i < n; i++) {
      v = (v << 1) | bit();
    }
    return v;
  }

  void skip(int n) {
    if (n < 0 || n > bitLength - pos) {
      throw const FormatException('HEVC: truncated RBSP');
    }
    pos += n;
  }

  int ue() {
    var zeros = 0;
    while (bit() == 0) {
      if (++zeros > 32) {
        throw const FormatException('HEVC: invalid Exp-Golomb code');
      }
    }
    return (1 << zeros) - 1 + bits(zeros);
  }

  int se() {
    final k = ue();
    return k.isOdd ? (k + 1) >> 1 : -(k >> 1);
  }

  void byteAlign() => pos = (pos + 7) & ~7;

  /// True while RBSP data (before the trailing stop bit) remains.
  bool get moreRbspData {
    var last = data.length - 1;
    while (last >= 0 && data[last] == 0) {
      last--;
    }
    if (last < 0) return false;
    final b = data[last];
    var stop = 7;
    while ((b >> (7 - stop)) & 1 == 0) {
      stop--;
    }
    return pos < last * 8 + stop;
  }
}
