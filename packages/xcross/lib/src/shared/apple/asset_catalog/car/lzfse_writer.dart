// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/lzfse_v2.dart';

/// Writes LZFSE streams for CoreUI renditions.
///
/// The LZVN opcode layout follows Apple's open-source lzfse project
/// (https://github.com/lzfse/lzfse, BSD-3-Clause, `lzvn_decode_base.c`).
@internal
abstract final class LzfseWriter {
  static const _minMatch = 3;
  static const _maxDistance = 0xFFFF;
  static const _hashBits = 14;

  /// Largest input [compress] accepts. libcompression's streaming decoder
  /// (`compression_stream_process`, which CoreUI uses for `KCBC` chunks)
  /// fails with an error once more than 0xC0000 bytes come out of an
  /// LZVN-only stream, although `compression_decode_buffer` decodes the
  /// same stream fine. Callers split larger data into separate streams.
  static const maxInputBytes = 0xC0000;

  /// [data] as an LZFSE stream: `bvx2` or `bvxn` blocks followed by `bvx$`.
  static Uint8List compress(Uint8List data) {
    if (data.length > maxInputBytes) {
      throw ArgumentError.value(
        data.length,
        'data.length',
        'exceeds LzfseWriter.maxInputBytes ($maxInputBytes)',
      );
    }
    final v2 = data.length >= 4096 ? LzfseV2Encoder(data) : null;
    final payload = _lzvn(data, v2);
    if (v2 != null) {
      final encoded = v2.finish();
      if (encoded.length < payload.length + 16) return encoded;
    }
    final out = BytesBuilder(copy: false)
      ..add('bvxn'.codeUnits)
      ..add(_u32(data.length))
      ..add(_u32(payload.length))
      ..add(payload)
      ..add(r'bvx$'.codeUnits);
    return out.toBytes();
  }

  /// [data] as a raw LZVN opcode stream, terminated by the end-of-stream
  /// opcode.
  static Uint8List lzvn(Uint8List data) => _lzvn(data, null);

  static Uint8List _lzvn(Uint8List data, LzfseV2Encoder? v2) {
    final out = BytesBuilder();
    final table = Int32List(1 << _hashBits)..fillRange(0, 1 << _hashBits, -1);
    final history = data.length >= 4096 ? Int32List(_maxDistance + 1) : null;
    var literalStart = 0;
    var previousDistance = -1;
    var i = 0;
    final end = data.length;

    int hash(int at) {
      final v =
          data[at] |
          data[at + 1] << 8 |
          data[at + 2] << 16 |
          data[at + 3] << 24;
      return ((v * 2654435761) & 0xFFFFFFFF) >> (32 - _hashBits);
    }

    int index(int position) {
      final h = hash(position);
      final candidate = table[h];
      history?[position & _maxDistance] = candidate;
      table[h] = position;
      return candidate;
    }

    while (i + 4 <= end) {
      // Try the previous distance (cheap to extend), then a hashed
      // candidate.
      var distance = 0;
      var length = 0;
      if (previousDistance > 0 && i - previousDistance >= 0) {
        length = _matchLength(data, i - previousDistance, i);
        if (length >= _minMatch) distance = previousDistance;
      }
      var candidate = index(i);
      for (
        var depth = 0;
        depth < 8 && candidate >= 0 && i - candidate <= _maxDistance;
        depth++
      ) {
        final candidateLength = _matchLength(data, candidate, i);
        if (candidateLength >= _minMatch && candidateLength > length + 1) {
          length = candidateLength;
          distance = i - candidate;
        }
        if (history == null || length >= 128) break;
        candidate = history[candidate & _maxDistance];
      }
      if (length < _minMatch) {
        i++;
        continue;
      }

      final literals = i - literalStart;
      v2?.add(literalStart, literals, length, distance);
      if (literals > 0) _literals(out, data, literalStart, literals);
      var rest = length;
      if (distance != previousDistance) {
        final first = length > 10 ? 10 : length;
        final opcode = (first - 3) << 3;
        if (distance < 0x600) {
          out
            ..addByte(opcode | (distance >> 8))
            ..addByte(distance & 0xFF);
        } else {
          out
            ..addByte(opcode | 7)
            ..addByte(distance & 0xFF)
            ..addByte(distance >> 8);
        }
        rest -= first;
      }
      while (rest > 0) {
        if (rest >= 16) {
          final run = rest > 271 ? 271 : rest;
          out
            ..addByte(0xF0)
            ..addByte(run - 16);
          rest -= run;
        } else {
          out.addByte(0xF0 | rest);
          rest = 0;
        }
      }
      previousDistance = distance;
      // Index a few positions inside the match to find later repeats.
      final matchEnd = i + length;
      for (
        var k = i + 1;
        k < matchEnd && k + 4 <= end;
        k += 1 + (length >> 4)
      ) {
        index(k);
      }
      i = matchEnd;
      literalStart = i;
    }

    v2?.add(literalStart, end - literalStart, 0, 1);
    _literals(out, data, literalStart, end - literalStart);
    out
      ..addByte(0x06)
      ..add(Uint8List(7));
    return out.toBytes();
  }

  static int _matchLength(Uint8List data, int from, int at) {
    var n = 0;
    while (at + n < data.length && data[from + n] == data[at + n]) {
      n++;
    }
    return n;
  }

  static void _literals(BytesBuilder out, Uint8List data, int start, int n) {
    for (var at = start; at < start + n; at += 271) {
      final left = start + n - at;
      _literalRun(out, data, at, left > 271 ? 271 : left);
    }
  }

  static void _literalRun(BytesBuilder out, Uint8List data, int start, int n) {
    if (n < 16) {
      out.addByte(0xE0 | n);
    } else {
      out
        ..addByte(0xE0)
        ..addByte(n - 16);
    }
    out.add(Uint8List.sublistView(data, start, start + n));
  }

  static Uint8List _u32(int value) =>
      Uint8List(4)..buffer.asByteData().setUint32(0, value, Endian.little);
}
