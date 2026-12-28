// The algorithm follows Apple's lzfse project, https://github.com/lzfse/lzfse:
//
// Copyright (c) 2015-2016, Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are met:
//
// 1. Redistributions of source code must retain the above copyright notice,
//    this list of conditions and the following disclaimer.
//
// 2. Redistributions in binary form must reproduce the above copyright notice,
//    this list of conditions and the following disclaimer in the documentation
//    and/or other materials provided with the distribution.
//
// 3. Neither the name of the copyright holder(s) nor the names of any
//    contributors may be used to endorse or promote products derived from this
//    software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
// IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
// ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE
// LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
// POSSIBILITY OF SUCH DAMAGE.

import 'dart:typed_data';

import 'package:meta/meta.dart';

/// Bits written lowest first, as LZFSE's finite state coder expects them.
@internal
final class LzfseBits {
  final bytes = BytesBuilder();
  int _pending = 0;
  int _count = 0;

  void push(int value, int width) {
    _pending |= value << _count;
    _count += width;
    while (_count >= 8) {
      bytes.addByte(_pending & 0xFF);
      _pending >>= 8;
      _count -= 8;
    }
  }

  /// Pads to a whole byte. Returns 7 minus the number of padding bits.
  int finish() {
    if (_count == 0) return 7;
    bytes.addByte(_pending);
    final used = _count;
    _pending = 0;
    _count = 0;
    return used - 1;
  }
}

/// Symbol frequencies scaled to [states], and the coder built from them.
@internal
final class LzfseFseTable {
  LzfseFseTable(this.states, List<int> occurrences)
    : freq = _normalize(states, occurrences) {
    var start = 0;
    for (final (i, f) in freq.indexed) {
      _starts[i] = start;
      start += f;
    }
  }

  final int states;
  final List<int> freq;
  late final Int32List _starts = Int32List(freq.length);

  static List<int> _normalize(int states, List<int> occurrences) {
    final freq = List.filled(occurrences.length, 0);
    var total = 0;
    for (final n in occurrences) {
      total += n;
    }
    final step = total == 0 ? 0 : (1 << 31) ~/ total;
    final shift = 31 - states.bitLength;
    var remaining = states;
    var largest = 0;
    var largestSymbol = 0;
    for (final (i, n) in occurrences.indexed) {
      var f = (((n * step) >> shift) + 1) >> 1;
      if (f == 0 && n != 0) f = 1;
      freq[i] = f;
      remaining -= f;
      if (f > largest) {
        largest = f;
        largestSymbol = i;
      }
    }
    if (-remaining < largest >> 2) {
      freq[largestSymbol] += remaining;
      return freq;
    }
    var overrun = -remaining;
    for (var by = 3; overrun != 0; by--) {
      for (var i = 0; i < freq.length && overrun != 0; i++) {
        if (freq[i] <= 1) continue;
        var n = (freq[i] - 1) >> by;
        if (n > overrun) n = overrun;
        freq[i] -= n;
        overrun -= n;
      }
    }
    return freq;
  }

  /// Codes [symbol] into [out] from [state] and returns the next state.
  int encode(int state, int symbol, LzfseBits out) {
    final f = freq[symbol];
    final wide = states.bitLength - f.bitLength;
    final width = state >= (f << wide) - states ? wide : wide - 1;
    out.push(state & ((1 << width) - 1), width);
    return _starts[symbol] - f + (states >> width) + (state >> width);
  }

  void write(LzfseBits out) {
    for (final f in freq) {
      if (f < 2) {
        out.push(f << 1, 2);
      } else if (f < 4) {
        out.push((f - 2) << 2 | 1, 3);
      } else if (f < 8) {
        out.push((f - 4) << 3 | 3, 5);
      } else if (f < 24) {
        out.push((f - 8) << 4 | 7, 8);
      } else {
        out.push((f - 24) << 4 | 15, 14);
      }
    }
  }
}

/// Encodes [_src] as `bvx2` blocks, making the same choices as Apple's
/// encoder.
@internal
final class LzfseV2Encoder {
  LzfseV2Encoder(this._src);

  static const _hashBits = 14;
  static const _width = 4;
  static const _goodMatch = 40;
  static const _maxLiterals = 315;
  static const _maxMatch = 2359;
  static const _maxDistance = 262139;
  // Apple's streaming encoder, which `actool` uses, sees at most this many
  // bytes at once. It stops a little before the end of a full buffer and moves
  // on, keeping the bytes a match can reach.
  static const _bufferSize = 0xC0000;
  static const _bufferMargin = 400;
  static const _historySize = 0x40000;
  static const _blockMatches = 10000;
  static const _blockLiterals = 4 * _blockMatches;

  static const _literalBits = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 3, 5, 8, //
  ];
  static const _matchBits = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 5, 8, 11, //
  ];
  static final _distanceBits = [for (var i = 0; i < 64; i++) i ~/ 4];
  static final _literalBase = _bases(_literalBits);
  static final _matchBase = _bases(_matchBits);
  static final _distanceBase = _bases(_distanceBits);

  static List<int> _bases(List<int> bits) {
    var next = 0;
    return [for (final width in bits) (next += 1 << width) - (1 << width)];
  }

  final Uint8List _src;
  late final ByteData _view = ByteData.sublistView(_src);
  final _out = BytesBuilder();
  final _literals = Uint8List(_blockLiterals);
  final _l = Int32List(_blockMatches);
  final _m = Int32List(_blockMatches);
  final _d = Int32List(_blockMatches);
  int _literalCount = 0;
  int _matchCount = 0;
  int _literal = 0;

  Uint8List encode() {
    const lines = 1 << _hashBits;
    final positions = Int32List(lines * _width)
      ..fillRange(0, lines * _width, -4 * _maxDistance);
    final values = Uint32List(lines * _width);
    // The pending match, none while its length is 0.
    var pendingAt = 0;
    var pendingFrom = 0;
    var pendingLength = 0;
    var bufferEnd = _bufferSize;
    for (var at = 0; ; at++) {
      while (bufferEnd < _src.length && at >= bufferEnd - _bufferMargin) {
        bufferEnd = at - _historySize + _bufferSize;
      }
      final last = bufferEnd >= _src.length;
      final end = last ? _src.length - 8 : bufferEnd - 8;
      if (last && at >= end) break;
      final value = _view.getUint32(at, Endian.little);
      final line =
          (((value * 2654435761) & 0xFFFFFFFF) >> (32 - _hashBits)) * _width;
      if (at >= _literal) {
        var length = 0;
        var from = 0;
        for (var k = line; k < line + _width; k++) {
          final candidate = positions[k];
          if (values[k] != value || candidate + _maxDistance < at) continue;
          final n = _matchLength(candidate, at, end - at);
          if (n > length) {
            length = n;
            from = candidate;
          }
        }
        if (length == 0) {
          if (at - _literal > 3 * _maxLiterals) {
            if (pendingLength > 0) {
              _add(pendingAt, pendingFrom, pendingLength);
              pendingLength = 0;
            } else {
              _add(_literal + _maxLiterals, _literal + _maxLiterals - 1, 0);
            }
          }
        } else {
          if (length > 100 * _maxMatch) length = 100 * _maxMatch;
          var begin = at;
          while (begin > _literal &&
              from > 0 &&
              _src[from - 1] == _src[begin - 1]) {
            begin--;
            from--;
          }
          length += at - begin;
          final overlaps = pendingAt + pendingLength > begin;
          if (length >= _goodMatch) {
            _add(begin, from, length);
            pendingLength = 0;
          } else if (pendingLength > 0 && overlaps) {
            if (length > pendingLength) {
              _add(begin, from, length);
            } else {
              _add(pendingAt, pendingFrom, pendingLength);
            }
            pendingLength = 0;
          } else {
            if (pendingLength > 0) _add(pendingAt, pendingFrom, pendingLength);
            pendingAt = begin;
            pendingFrom = from;
            pendingLength = length;
          }
        }
      }
      for (var k = line + _width - 1; k > line; k--) {
        positions[k] = positions[k - 1];
        values[k] = values[k - 1];
      }
      positions[line] = at;
      values[line] = value;
    }
    if (pendingLength > 0) _add(pendingAt, pendingFrom, pendingLength);
    if (_literal < _src.length) _add(_src.length, _src.length - 1, 0);
    _flush();
    _out.add(r'bvx$'.codeUnits);
    return _out.toBytes();
  }

  int _matchLength(int from, int at, int max) {
    var length = 4;
    while (length < max) {
      final stop = length + 8;
      while (length < stop && _src[from + length] == _src[at + length]) {
        length++;
      }
      if (length < stop) break;
    }
    return length;
  }

  /// Adds the literals before [at] and a match of [length] bytes with [from].
  void _add(int at, int from, int length) {
    if (_push(at, from, length)) return;
    _flush();
    if (!_push(at, from, length)) {
      throw StateError('LZFSE match does not fit an empty block');
    }
  }

  bool _push(int at, int from, int length) {
    final savedMatches = _matchCount;
    final savedLiterals = _literalCount;
    final savedLiteral = _literal;
    var literals = at - _literal;
    var match = length;
    final distance = at - from;
    var fits = true;
    while (fits && literals > _maxLiterals) {
      fits = _pushPart(_maxLiterals, 0, 1);
      literals -= _maxLiterals;
    }
    while (fits && match > _maxMatch) {
      fits = _pushPart(literals, _maxMatch, distance);
      literals = 0;
      match -= _maxMatch;
    }
    if (fits && (literals > 0 || match > 0)) {
      fits = _pushPart(literals, match, distance);
    }
    if (!fits) {
      _matchCount = savedMatches;
      _literalCount = savedLiterals;
      _literal = savedLiteral;
    }
    return fits;
  }

  bool _pushPart(int literals, int match, int distance) {
    if (_matchCount + 9 > _blockMatches ||
        _literalCount + literals + 16 > _blockLiterals) {
      return false;
    }
    _l[_matchCount] = literals;
    _m[_matchCount] = match;
    _d[_matchCount++] = distance;
    _literals.setRange(_literalCount, _literalCount + literals, _src, _literal);
    _literalCount += literals;
    _literal += literals + match;
    return true;
  }

  static int _symbol(List<int> bases, int value) {
    var low = 0;
    var high = bases.length;
    while (high - low > 1) {
      final middle = (low + high) >> 1;
      if (bases[middle] <= value) {
        low = middle;
      } else {
        high = middle;
      }
    }
    return low;
  }

  /// Writes the collected matches as one block.
  void _flush() {
    if (_literalCount == 0 && _matchCount == 0) return;
    while (_literalCount & 3 != 0) {
      _literals[_literalCount++] = 0;
    }
    final lCounts = List.filled(20, 0);
    final mCounts = List.filled(20, 0);
    final dCounts = List.filled(64, 0);
    final literalCounts = List.filled(256, 0);
    var rawBytes = 0;
    var previous = 0;
    for (var i = 0; i < _matchCount; i++) {
      if (_d[i] == previous) {
        _d[i] = 0;
      } else {
        previous = _d[i];
      }
      rawBytes += _l[i] + _m[i];
      lCounts[_symbol(_literalBase, _l[i])]++;
      mCounts[_symbol(_matchBase, _m[i])]++;
      dCounts[_symbol(_distanceBase, _d[i])]++;
    }
    for (var i = 0; i < _literalCount; i++) {
      literalCounts[_literals[i]]++;
    }
    final lTable = LzfseFseTable(64, lCounts);
    final mTable = LzfseFseTable(64, mCounts);
    final dTable = LzfseFseTable(256, dCounts);
    final literalTable = LzfseFseTable(1024, literalCounts);
    final tables = LzfseBits();
    for (final table in [lTable, mTable, dTable, literalTable]) {
      table.write(tables);
    }
    tables.finish();

    final literalOut = LzfseBits();
    final states = [0, 0, 0, 0];
    for (var i = _literalCount - 1; i >= 0; i--) {
      states[i & 3] = literalTable.encode(
        states[i & 3],
        _literals[i],
        literalOut,
      );
    }
    final literalTail = literalOut.finish();

    final matchOut = LzfseBits()..bytes.add(Uint8List(8));
    var lState = 0;
    var mState = 0;
    var dState = 0;
    int code(
      LzfseFseTable table,
      List<int> bases,
      List<int> bits,
      int state,
      int value,
    ) {
      final symbol = _symbol(bases, value);
      matchOut.push(value - bases[symbol], bits[symbol]);
      return table.encode(state, symbol, matchOut);
    }

    for (var i = _matchCount - 1; i >= 0; i--) {
      dState = code(dTable, _distanceBase, _distanceBits, dState, _d[i]);
      mState = code(mTable, _matchBase, _matchBits, mState, _m[i]);
      lState = code(lTable, _literalBase, _literalBits, lState, _l[i]);
    }
    final matchTail = matchOut.finish();

    final header = ByteData(28)
      ..setUint32(0, rawBytes, Endian.little)
      ..setUint64(
        4,
        _literalCount |
            literalOut.bytes.length << 20 |
            _matchCount << 40 |
            literalTail << 60,
        Endian.little,
      )
      ..setUint64(
        12,
        states[0] |
            states[1] << 10 |
            states[2] << 20 |
            states[3] << 30 |
            matchOut.bytes.length << 40 |
            matchTail << 60,
        Endian.little,
      )
      ..setUint64(
        20,
        32 + tables.bytes.length | lState << 32 | mState << 42 | dState << 52,
        Endian.little,
      );
    _out
      ..add('bvx2'.codeUnits)
      ..add(header.buffer.asUint8List())
      ..add(tables.bytes.takeBytes())
      ..add(literalOut.bytes.takeBytes())
      ..add(matchOut.bytes.takeBytes());
    _literalCount = 0;
    _matchCount = 0;
  }
}
