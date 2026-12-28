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

/// A candidate match: `begin..end` repeats the bytes [distance] earlier, and
/// [gain] is roughly how many bytes encoding it saves.
@internal
typedef LzvnMatch = ({int begin, int end, int distance, int gain});

/// Encodes [_src] as LZVN opcodes, making the same choices as Apple's open
/// source encoder.
///
/// The one macOS ships sometimes picks other matches in noisy data, so blocks
/// under 4096 bytes may differ from `actool`'s while decoding to the same bytes.
@internal
final class LzvnEncoder {
  LzvnEncoder(this._src);

  static const _hashValues = 1 << 14;
  static const _width = 4;
  static const _maxDistance = 0xFFFF;
  static const _minSource = 8;
  static const _margin = 8;
  static const _maxBacklog = 400;
  static const _maxRun = 271;

  final Uint8List _src;
  late final ByteData _view = ByteData.sublistView(_src);
  final _out = BytesBuilder();
  int _literal = 0;
  int _previousDistance = 0;

  Uint8List encode() {
    if (_src.length >= _minSource) _encodeMatches();
    _literalRuns(_src.length - _literal, 0);
    _out
      ..addByte(0x06)
      ..add(Uint8List(7));
    return _out.toBytes();
  }

  int _load4(int at) => _view.getUint32(at, Endian.little);

  static int _equalBytes(int difference) {
    if (difference == 0) return 4;
    if (difference & 0xFF != 0) return 0;
    if (difference & 0xFFFF != 0) return 1;
    return difference & 0xFFFFFF != 0 ? 2 : 3;
  }

  void _encodeMatches() {
    final positions = Int32List(_hashValues * _width);
    final values = Uint32List(_hashValues * _width)
      ..fillRange(0, _hashValues * _width, _load4(0));
    LzvnMatch? pending;
    final end = _src.length - _margin;
    for (var at = 0; at < end; at++) {
      final value = _load4(at);
      final line =
          ((((value & 0xFFFFFF) * (1 + (1 << 6) + (1 << 12))) & 0xFFFFFFFF) >>
                  12 &
              (_hashValues - 1)) *
          _width;
      if (at >= _literal) {
        LzvnMatch? incoming;
        for (var k = 0; k < _width; k++) {
          final candidate = _match(
            positions[line + k],
            at,
            _equalBytes(values[line + k] ^ value),
          );
          incoming = _better(incoming, candidate);
        }
        if (_previousDistance != 0) {
          final from = at - _previousDistance;
          final match = _match(from, at, _equalBytes(_load4(from) ^ value));
          if (match != null) {
            incoming = _better(incoming, (
              begin: match.begin,
              end: match.end,
              distance: match.distance,
              gain: match.end - match.begin - 1,
            ));
          }
        }
        if (incoming == null) {
          if (at - _literal >= _maxBacklog) {
            if (pending != null) {
              _emit(pending);
              pending = null;
            } else {
              _literalRuns(_maxRun, 0);
            }
          }
        } else if (pending == null) {
          pending = incoming;
        } else if (pending.end <= incoming.begin) {
          _emit(pending);
          pending = incoming;
        } else {
          _emit(incoming.gain > pending.gain ? incoming : pending);
          pending = null;
        }
      }
      for (var k = line + _width - 1; k > line; k--) {
        positions[k] = positions[k - 1];
        values[k] = values[k - 1];
      }
      positions[line] = at;
      values[line] = value;
    }
  }

  static LzvnMatch? _better(LzvnMatch? best, LzvnMatch? candidate) {
    if (candidate == null) return best;
    final gain = best?.gain ?? 0;
    final end = best?.end ?? 0;
    return candidate.gain > gain ||
            candidate.gain == gain && candidate.end > end + 1
        ? candidate
        : best;
  }

  /// The match of [at] with [from], of which [equal] (at most 4) bytes are
  /// known to agree, extended both ways.
  LzvnMatch? _match(int from, int at, int equal) {
    final distance = at - from;
    if (equal < 3 || distance <= 0 || distance > _maxDistance) return null;
    var count = equal;
    var end = at + count;
    while (count == 4 && end + 4 < _src.length) {
      count = _equalBytes(_load4(end) ^ _load4(end - distance));
      end += count;
    }
    var begin = at;
    while (begin > distance &&
        begin > _literal &&
        _src[begin - 1] == _src[begin - distance - 1]) {
      begin--;
    }
    return (
      begin: begin,
      end: end,
      distance: distance,
      gain: end - begin - (distance < 0x600 ? 2 : 3),
    );
  }

  /// Writes literal-only opcodes for [count] bytes until at most [keep] are
  /// left, and returns how many are.
  int _literalRuns(int count, int keep) {
    var left = count;
    while (left > 15) {
      final run = left < _maxRun ? left : _maxRun;
      _out
        ..addByte(0xE0)
        ..addByte(run - 16);
      _copy(run);
      left -= run;
    }
    if (left > keep) {
      _out.addByte(0xE0 + left);
      _copy(left);
      left = 0;
    }
    return left;
  }

  void _copy(int count) {
    _out.add(Uint8List.sublistView(_src, _literal, _literal + count));
    _literal += count;
  }

  void _emit(LzvnMatch match) {
    final literals = _literalRuns(match.begin - _literal, 3);
    final distance = match.distance;
    var rest = match.end - match.begin;
    final room = 10 - 2 * literals;
    final first = rest <= room ? rest : room;
    rest -= first;
    final short = first - 3;
    final prefix = literals << 6 | short << 3;
    if (distance == _previousDistance) {
      _out.addByte(literals == 0 ? 0xF0 + first : prefix | 6);
    } else if (distance < 0x600) {
      _out
        ..addByte(prefix | distance >> 8)
        ..addByte(distance & 0xFF);
    } else if (distance >= 1 << 14 || rest == 0 || first + rest > 34) {
      _out
        ..addByte(prefix | 7)
        ..addByte(distance & 0xFF)
        ..addByte(distance >> 8);
    } else {
      final length = short + rest;
      final packed = distance << 2 | length & 3;
      rest = 0;
      _out
        ..addByte(0xA0 + (length >> 2) + (literals << 3))
        ..addByte(packed & 0xFF)
        ..addByte(packed >> 8);
    }
    _copy(literals);
    while (rest > 15) {
      final run = rest < _maxRun ? rest : _maxRun;
      _out
        ..addByte(0xF0)
        ..addByte(run - 16);
      rest -= run;
    }
    if (rest > 0) _out.addByte(0xF0 + rest);
    _previousDistance = distance;
    _literal = match.end;
  }
}
