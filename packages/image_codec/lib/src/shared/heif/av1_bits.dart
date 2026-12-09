// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

/// MSB-first bit reader over a byte range (AV1 spec 4.10, 8.1).
@internal
final class Av1BitReader {
  Av1BitReader(this.data, [int start = 0, int? end])
    : _pos = start * 8,
      _end = (end ?? data.length) * 8;

  final Uint8List data;
  int _pos;
  final int _end;

  /// Bit position from the start of [data].
  int get position => _pos;
  int get bytePosition => _pos >> 3;

  int bit() {
    if (_pos >= _end) {
      throw const FormatException('AV1: unexpected end of OBU data');
    }
    final b = (data[_pos >> 3] >> (7 - (_pos & 7))) & 1;
    _pos++;
    return b;
  }

  /// f(n), n <= 32.
  int f(int n) {
    var x = 0;
    for (var i = 0; i < n; i++) {
      x = (x << 1) | bit();
    }
    return x;
  }

  bool flag() => bit() == 1;

  /// su(n): signed integer using n bits.
  int su(int n) {
    var value = f(n);
    final signMask = 1 << (n - 1);
    if ((value & signMask) != 0) value -= 2 * signMask;
    return value;
  }

  /// ns(n): non-symmetric unsigned value in 0..n-1.
  int ns(int n) {
    var w = 0;
    var x = n;
    while (x != 0) {
      x >>= 1;
      w++;
    }
    final m = (1 << w) - n;
    final v = f(w - 1);
    if (v < m) return v;
    final extra = bit();
    return (v << 1) - m + extra;
  }

  int uvlc() {
    var leadingZeros = 0;
    while (bit() == 0) {
      leadingZeros++;
      if (leadingZeros >= 32) {
        throw const FormatException('AV1: invalid uvlc value');
      }
    }
    if (leadingZeros >= 32) return (1 << 32) - 1;
    return f(leadingZeros) + (1 << leadingZeros) - 1;
  }

  /// le(n): little-endian n bytes (byte aligned).
  int le(int n) {
    var t = 0;
    for (var i = 0; i < n; i++) {
      t += f(8) << (i * 8);
    }
    return t;
  }

  void byteAlign() {
    _pos = (_pos + 7) & ~7;
  }

  void seekByte(int byte) {
    _pos = byte * 8;
  }
}

/// Reads a leb128 value from [data] at [offset]; returns (value, length).
@internal
(int, int) readLeb128(Uint8List data, int offset, int end) {
  var value = 0;
  for (var i = 0; i < 8; i++) {
    if (offset + i >= end) {
      throw const FormatException('AV1: truncated leb128 value');
    }
    final b = data[offset + i];
    value |= (b & 0x7f) << (i * 7);
    if ((b & 0x80) == 0) return (value, i + 1);
  }
  throw const FormatException('AV1: invalid leb128 value');
}
