// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

/// The AV1 symbol (arithmetic) decoder, spec 8.2.
@internal
final class Av1SymbolDecoder {
  Av1SymbolDecoder(this._data, int start, int size, {required this.adapt})
    : _bitPos = start * 8,
      _endBit = (start + size) * 8 {
    if (size <= 0) {
      throw const FormatException('AV1: empty tile data');
    }
    final numBits = size * 8 < 15 ? size * 8 : 15;
    final buf = _readBits(numBits);
    final padded = buf << (15 - numBits);
    _value = ((1 << 15) - 1) ^ padded;
    _range = 1 << 15;
    _maxBits = 8 * size - 15;
  }

  final Uint8List _data;
  int _bitPos;
  final int _endBit;
  int _value = 0;
  int _range = 0;
  int _maxBits = 0;

  /// Whether CDFs adapt (`disable_cdf_update == 0`).
  final bool adapt;

  int _readBits(int n) {
    var x = 0;
    for (var i = 0; i < n; i++) {
      final p = _bitPos++;
      final bit = p < _endBit ? (_data[p >> 3] >> (7 - (p & 7))) & 1 : 0;
      x = (x << 1) | bit;
    }
    return x;
  }

  void _renormalize() {
    final bits = 15 - (_range.bitLength - 1);
    if (bits == 0) return;
    _range <<= bits;
    var numBits = _maxBits > 0 ? _maxBits : 0;
    if (bits < numBits) numBits = bits;
    final newData = _readBits(numBits);
    final padded = newData << (bits - numBits);
    _value = padded ^ (((_value + 1) << bits) - 1);
    _maxBits -= bits;
  }

  /// read_symbol(cdf) for the [n]-symbol CDF at [cdf][off..off+n].
  int symbol(Uint16List cdf, int off, int n) {
    var cur = _range;
    var prev = 0;
    var sym = -1;
    final r8 = _range >> 8;
    do {
      sym++;
      prev = cur;
      final f = (1 << 15) - cdf[off + sym];
      cur = ((r8 * (f >> 6)) >> 1) + 4 * (n - sym - 1);
    } while (_value < cur);
    _range = prev - cur;
    _value -= cur;
    _renormalize();
    if (adapt) {
      final cnt = cdf[off + n];
      final rate =
          3 +
          (cnt > 15 ? 1 : 0) +
          (cnt > 31 ? 1 : 0) +
          (n >= 4
              ? 2
              : n >= 2
              ? 1
              : 0);
      for (var i = 0; i < n - 1; i++) {
        final c = cdf[off + i];
        if (i < sym) {
          cdf[off + i] = c - (c >> rate);
        } else {
          cdf[off + i] = c + (((1 << 15) - c) >> rate);
        }
      }
      if (cnt < 32) cdf[off + n] = cnt + 1;
    }
    return sym;
  }

  /// A binary symbol with a 3-entry CDF at [off].
  bool flag(Uint16List cdf, int off) => symbol(cdf, off, 2) == 1;

  int readBool() {
    // cdf = {1 << 14, 1 << 15, 0}, no adaptation.
    final r8 = _range >> 8;
    final cur0 = ((r8 * ((1 << 14) >> 6)) >> 1) + 4;
    int sym;
    int cur;
    int prev;
    if (_value < cur0) {
      sym = 1;
      prev = cur0;
      cur = 0;
    } else {
      sym = 0;
      prev = _range;
      cur = cur0;
    }
    _range = prev - cur;
    _value -= cur;
    _renormalize();
    return sym;
  }

  int literal(int n) {
    var x = 0;
    for (var i = 0; i < n; i++) {
      x = 2 * x + readBool();
    }
    return x;
  }

  /// NS(n) coded with read_literal bits.
  int ns(int n) {
    var w = 0;
    var x = n;
    while (x != 0) {
      x >>= 1;
      w++;
    }
    final m = (1 << w) - n;
    final v = literal(w - 1);
    if (v < m) return v;
    final extra = literal(1);
    return (v << 1) - m + extra;
  }
}
