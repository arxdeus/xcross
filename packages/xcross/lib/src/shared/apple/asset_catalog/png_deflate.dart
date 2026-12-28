// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

/// Raw deflate that emits the same bits as stock zlib 1.2.12 at level 9,
/// memLevel 9 and `Z_FILTERED`: the settings Xcode packs icon PNGs with.
///
/// `dart:io` cannot stand in for it. The SDK links Chromium's zlib, whose
/// hashing depends on the CPU, so equal settings still pick other matches.
///
/// The match finder and the tree builder follow zlib's `deflate_slow` and
/// `trees.c` step by step, since every tie they break shows in the output.
@internal
final class PngDeflate {
  PngDeflate._(this._input, this._windowSize)
    : _window = Uint8List(2 * _windowSize),
      _prev = Uint16List(_windowSize);

  /// Compresses [input] as one stream. With [finish] the last block is marked
  /// final, otherwise the stream ends like `Z_SYNC_FLUSH`, on a byte boundary
  /// after an empty stored block.
  static Uint8List compress(
    Uint8List input, {
    int windowBits = 15,
    bool finish = true,
  }) => PngDeflate._(input, 1 << windowBits)._run(finish);

  static const _minMatch = 3;
  static const _maxMatch = 258;
  static const _minLookahead = _maxMatch + _minMatch + 1;
  static const _goodMatch = 32;
  static const _maxChain = 4096;
  static const _hashMask = 0xffff;

  /// Symbols per block for memLevel 9.
  static const _symbolLimit = (1 << 15) - 1;

  final Uint8List _input;
  final int _windowSize;
  final Uint8List _window;
  final Uint16List _prev;
  final _head = Uint16List(_hashMask + 1);
  final _out = DeflateBitWriter();

  final _distances = Uint16List(_symbolLimit);
  final _lengths = Uint8List(_symbolLimit);
  var _symbols = 0;
  final _literalTree = DeflateTree(_literalSpec);
  final _distanceTree = DeflateTree(_distanceSpec);
  final _bitLengthTree = DeflateTree(_bitLengthSpec);

  int _inputPos = 0;
  int _start = 0;
  int _lookahead = 0;
  int _blockStart = 0;
  int _matchStart = 0;

  late final int _maxDistance = _windowSize - _minLookahead;

  Uint8List _run(bool finish) {
    _initBlock();
    var matchLength = _minMatch - 1;
    var matchAvailable = false;
    while (true) {
      if (_lookahead < _minLookahead) {
        _fillWindow();
        if (_lookahead == 0) break;
      }
      var hashHead = 0;
      if (_lookahead >= _minMatch) hashHead = _insert(_start);

      final previousLength = matchLength;
      final previousMatch = _matchStart;
      matchLength = _minMatch - 1;
      if (hashHead != 0 &&
          previousLength < _maxMatch &&
          _start - hashHead <= _maxDistance) {
        matchLength = _longestMatch(hashHead, previousLength);
        // Z_FILTERED: matches this short cost more than literals.
        if (matchLength <= 5) matchLength = _minMatch - 1;
      }

      if (previousLength >= _minMatch && matchLength <= previousLength) {
        final maxInsert = _start + _lookahead - _minMatch;
        final full = _tally(
          _start - 1 - previousMatch,
          previousLength - _minMatch,
        );
        _lookahead -= previousLength - 1;
        for (var left = previousLength - 2; left > 0; left--) {
          if (++_start <= maxInsert) _insert(_start);
        }
        matchAvailable = false;
        matchLength = _minMatch - 1;
        _start++;
        if (full) _flushBlock(last: false);
      } else {
        if (matchAvailable && _tally(0, _window[_start - 1])) {
          _flushBlock(last: false);
        }
        matchAvailable = true;
        _start++;
        _lookahead--;
      }
    }
    if (matchAvailable) _tally(0, _window[_start - 1]);
    if (finish) {
      _flushBlock(last: true);
      _out.align();
    } else {
      if (_symbols > 0) _flushBlock(last: false);
      _out
        ..bits(0, 3)
        ..stored(_window, 0, 0);
    }
    return _out.takeBytes();
  }

  int _insert(int at) {
    final hash =
        ((_window[at] << 12) ^ (_window[at + 1] << 6) ^ _window[at + 2]) &
        _hashMask;
    final head = _head[hash];
    _prev[at & (_windowSize - 1)] = head;
    _head[hash] = at;
    return head;
  }

  void _fillWindow() {
    do {
      if (_start >= _windowSize + _maxDistance) {
        _window.setRange(0, _windowSize, _window, _windowSize);
        _matchStart -= _windowSize;
        _start -= _windowSize;
        _blockStart -= _windowSize;
        _slide(_head);
        _slide(_prev);
      }
      final end = _start + _lookahead;
      final room = _window.length - end;
      final left = _input.length - _inputPos;
      if (left == 0) return;
      final count = left < room ? left : room;
      _window.setRange(end, end + count, _input, _inputPos);
      _inputPos += count;
      _lookahead += count;
    } while (_lookahead < _minLookahead && _inputPos < _input.length);
  }

  void _slide(Uint16List table) {
    for (var i = 0; i < table.length; i++) {
      final at = table[i];
      table[i] = at >= _windowSize ? at - _windowSize : 0;
    }
  }

  int _longestMatch(int newest, int previousLength) {
    final window = _window;
    final start = _start;
    final limit = start > _maxDistance ? start - _maxDistance : 0;
    final longest = _lookahead < _maxMatch ? _lookahead : _maxMatch;
    var chain = previousLength >= _goodMatch ? _maxChain >> 2 : _maxChain;
    var best = previousLength;
    var candidate = newest;
    do {
      if (best < longest &&
          window[candidate + best] == window[start + best] &&
          window[candidate + best - 1] == window[start + best - 1] &&
          window[candidate] == window[start]) {
        var length = 1;
        while (length < longest &&
            window[candidate + length] == window[start + length]) {
          length++;
        }
        if (length > best) {
          _matchStart = candidate;
          best = length;
          if (length >= longest) break;
        }
      }
      candidate = _prev[candidate & (_windowSize - 1)];
    } while (candidate > limit && --chain != 0);
    return best < _lookahead ? best : _lookahead;
  }

  /// Records a literal ([distance] 0) or a match, true once the block is full.
  bool _tally(int distance, int value) {
    _distances[_symbols] = distance;
    _lengths[_symbols++] = value;
    if (distance == 0) {
      _literalTree.frequency[value]++;
    } else {
      _literalTree.frequency[_lengthCode[value] + 257]++;
      _distanceTree.frequency[_distanceCode(distance - 1)]++;
    }
    return _symbols == _symbolLimit;
  }

  void _initBlock() {
    _literalTree.frequency.fillRange(0, _literalTree.frequency.length, 0);
    _distanceTree.frequency.fillRange(0, _distanceTree.frequency.length, 0);
    _bitLengthTree.frequency.fillRange(0, _bitLengthTree.frequency.length, 0);
    _literalTree.frequency[_endOfBlock] = 1;
    _symbols = 0;
  }

  void _flushBlock({required bool last}) {
    final storedLength = _start - _blockStart;
    _literalTree.build();
    _distanceTree.build();
    _scanLengths(_literalTree, _countLength);
    _scanLengths(_distanceTree, _countLength);
    _bitLengthTree.build();
    var orders = _bitLengthOrder.length - 1;
    while (orders >= 3 && _bitLengthTree.length[_bitLengthOrder[orders]] == 0) {
      orders--;
    }
    final dynamicBits =
        _literalTree.dynamicBits +
        _distanceTree.dynamicBits +
        _bitLengthTree.dynamicBits +
        3 * (orders + 1) +
        5 +
        5 +
        4;
    final staticBits = _literalTree.fixedBits + _distanceTree.fixedBits;
    final dynamicBytes = (dynamicBits + 3 + 7) >> 3;
    final staticBytes = (staticBits + 3 + 7) >> 3;
    final bestBytes = staticBytes <= dynamicBytes ? staticBytes : dynamicBytes;

    final finalBit = last ? 1 : 0;
    // Once the window slid past the block start its bytes are gone.
    if (storedLength + 4 <= bestBytes && _blockStart >= 0) {
      _out
        ..bits(finalBit, 3)
        ..stored(_window, _blockStart, storedLength);
    } else if (staticBytes == bestBytes) {
      _out.bits((1 << 1) + finalBit, 3);
      _writeSymbols(
        _literalSpec.fixedCode,
        _literalSpec.fixedLength,
        _distanceSpec.fixedCode,
        _distanceSpec.fixedLength,
      );
    } else {
      _out
        ..bits((2 << 1) + finalBit, 3)
        ..bits(_literalTree.maxCode + 1 - 257, 5)
        ..bits(_distanceTree.maxCode + 1 - 1, 5)
        ..bits(orders + 1 - 4, 4);
      for (var i = 0; i <= orders; i++) {
        _out.bits(_bitLengthTree.length[_bitLengthOrder[i]], 3);
      }
      _scanLengths(_literalTree, _writeLength);
      _scanLengths(_distanceTree, _writeLength);
      _writeSymbols(
        _literalTree.code,
        _literalTree.length,
        _distanceTree.code,
        _distanceTree.length,
      );
    }
    _initBlock();
    _blockStart = _start;
  }

  /// Run-length encodes the code lengths of [tree]: symbol, extra value and
  /// extra bit count go to [emit].
  void _scanLengths(DeflateTree tree, void Function(int, int, int) emit) {
    final lengths = tree.length;
    var previous = -1;
    var next = lengths[0];
    var count = 0;
    var maxCount = next == 0 ? 138 : 7;
    var minCount = next == 0 ? 3 : 4;
    for (var n = 0; n <= tree.maxCode; n++) {
      final current = next;
      next = n < tree.maxCode ? lengths[n + 1] : -1;
      if (++count < maxCount && current == next) continue;
      if (count < minCount) {
        for (; count > 0; count--) {
          emit(current, 0, 0);
        }
      } else if (current != 0) {
        if (current != previous) {
          emit(current, 0, 0);
          count--;
        }
        emit(16, count - 3, 2);
      } else if (count <= 10) {
        emit(17, count - 3, 3);
      } else {
        emit(18, count - 11, 7);
      }
      count = 0;
      previous = current;
      if (next == 0) {
        maxCount = 138;
        minCount = 3;
      } else if (current == next) {
        maxCount = 6;
        minCount = 3;
      } else {
        maxCount = 7;
        minCount = 4;
      }
    }
  }

  void _countLength(int symbol, int _, int _) =>
      _bitLengthTree.frequency[symbol]++;

  void _writeLength(int symbol, int extra, int extraBits) {
    _out
      ..bits(_bitLengthTree.code[symbol], _bitLengthTree.length[symbol])
      ..bits(extra, extraBits);
  }

  void _writeSymbols(
    Uint16List literalCode,
    Uint8List literalLength,
    Uint16List distanceCode,
    Uint8List distanceLength,
  ) {
    for (var i = 0; i < _symbols; i++) {
      final value = _lengths[i];
      if (_distances[i] == 0) {
        _out.bits(literalCode[value], literalLength[value]);
        continue;
      }
      final length = _lengthCode[value];
      _out
        ..bits(literalCode[length + 257], literalLength[length + 257])
        ..bits(value - _lengthBase[length], _lengthExtra[length]);
      final distance = _distances[i] - 1;
      final code = _distanceCode(distance);
      _out
        ..bits(distanceCode[code], distanceLength[code])
        ..bits(distance - _distanceBase[code], _distanceExtra[code]);
    }
    _out.bits(literalCode[_endOfBlock], literalLength[_endOfBlock]);
  }
}

const _endOfBlock = 256;
const _maxBits = 15;

const _lengthExtra = [
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, //
  3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
];
const _distanceExtra = [
  0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, //
  7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
];
const _bitLengthExtra = [
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 3, 7, //
];
const _bitLengthOrder = [
  16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15, //
];

/// First match length (minus 3) of each length code. The longest match has a
/// code of its own.
final _lengthBase = _bases(_lengthExtra)..[28] = 255;
final _distanceBase = _bases(_distanceExtra);
final _lengthCode = _lengthCodes();

Uint16List _bases(List<int> extra) {
  final bases = Uint16List(extra.length);
  for (var i = 1; i < extra.length; i++) {
    bases[i] = bases[i - 1] + (1 << extra[i - 1]);
  }
  return bases;
}

Uint8List _lengthCodes() {
  final codes = Uint8List(256);
  for (var code = 0; code < 28; code++) {
    for (var i = 0; i < 1 << _lengthExtra[code]; i++) {
      codes[_lengthBase[code] + i] = code;
    }
  }
  return codes..[255] = 28;
}

int _distanceCode(int distance) {
  if (distance < 4) return distance;
  final bits = distance.bitLength;
  return 2 * (bits - 1) + ((distance >> (bits - 2)) & 1);
}

final _literalSpec = DeflateTreeSpec(
  size: 286,
  extra: _lengthExtra,
  extraBase: 257,
  maxLength: _maxBits,
  fixed: [
    for (var i = 0; i < 144; i++) 8,
    for (var i = 144; i < 256; i++) 9,
    for (var i = 256; i < 280; i++) 7,
    for (var i = 280; i < 288; i++) 8,
  ],
);
final _distanceSpec = DeflateTreeSpec(
  size: 30,
  extra: _distanceExtra,
  extraBase: 0,
  maxLength: _maxBits,
  fixed: List.filled(30, 5),
);
final _bitLengthSpec = DeflateTreeSpec(
  size: 19,
  extra: _bitLengthExtra,
  extraBase: 0,
  maxLength: 7,
  fixed: const [],
);

@internal
final class DeflateTreeSpec {
  DeflateTreeSpec({
    required this.size,
    required this.extra,
    required this.extraBase,
    required this.maxLength,
    required List<int> fixed,
  }) : fixedLength = Uint8List.fromList(fixed),
       fixedCode = _codes(Uint8List.fromList(fixed));

  final int size;
  final List<int> extra;
  final int extraBase;
  final int maxLength;
  final Uint8List fixedLength;
  final Uint16List fixedCode;
}

/// Canonical Huffman codes for [lengths], bit-reversed as deflate sends them.
Uint16List _codes(Uint8List lengths) {
  final counts = Uint16List(_maxBits + 1);
  for (final length in lengths) {
    if (length != 0) counts[length]++;
  }
  final next = Uint16List(_maxBits + 1);
  for (var bits = 1; bits <= _maxBits; bits++) {
    next[bits] = (next[bits - 1] + counts[bits - 1]) << 1;
  }
  final codes = Uint16List(lengths.length);
  for (var n = 0; n < lengths.length; n++) {
    if (lengths[n] == 0) continue;
    var code = next[lengths[n]]++;
    var reversed = 0;
    for (var i = 0; i < lengths[n]; i++) {
      reversed = (reversed << 1) | (code & 1);
      code >>= 1;
    }
    codes[n] = reversed;
  }
  return codes;
}

/// One block's Huffman tree, built like `build_tree` in zlib's `trees.c`.
@internal
final class DeflateTree {
  DeflateTree(this.spec)
    : frequency = Uint32List(2 * spec.size + 1),
      length = Uint8List(2 * spec.size + 1);

  final DeflateTreeSpec spec;
  final Uint32List frequency;

  /// Code length per symbol. Inner nodes follow the symbols while building.
  final Uint8List length;
  Uint16List code = Uint16List(0);
  int maxCode = 0;

  /// Size of the block's symbols with these codes and with the fixed ones.
  int dynamicBits = 0;
  int fixedBits = 0;

  late final _parent = Uint16List(length.length);
  late final _depth = Uint8List(length.length);
  late final _heap = Uint16List(length.length);
  int _heapLength = 0;

  bool _smaller(int a, int b) =>
      frequency[a] < frequency[b] ||
      (frequency[a] == frequency[b] && _depth[a] <= _depth[b]);

  void _siftDown(int root) {
    final value = _heap[root];
    var k = root;
    for (var j = k * 2; j <= _heapLength; j *= 2) {
      if (j < _heapLength && _smaller(_heap[j + 1], _heap[j])) j++;
      if (_smaller(value, _heap[j])) break;
      _heap[k] = _heap[j];
      k = j;
    }
    _heap[k] = value;
  }

  void build() {
    final size = spec.size;
    var heapMax = _heap.length;
    _heapLength = 0;
    maxCode = -1;
    for (var n = 0; n < size; n++) {
      length[n] = 0;
      if (frequency[n] == 0) continue;
      _heap[++_heapLength] = maxCode = n;
      _depth[n] = 0;
    }
    // Deflate wants at least two codes. zlib counts the forced ones as free.
    var forced = 0;
    while (_heapLength < 2) {
      final node = _heap[++_heapLength] = maxCode < 2 ? ++maxCode : 0;
      frequency[node] = 1;
      _depth[node] = 0;
      forced |= 1 << node;
    }
    for (var n = _heapLength ~/ 2; n >= 1; n--) {
      _siftDown(n);
    }
    var node = size;
    do {
      final n = _heap[1];
      _heap[1] = _heap[_heapLength--];
      _siftDown(1);
      final m = _heap[1];
      _heap[--heapMax] = n;
      _heap[--heapMax] = m;
      frequency[node] = frequency[n] + frequency[m];
      _depth[node] = (_depth[n] >= _depth[m] ? _depth[n] : _depth[m]) + 1;
      _parent[n] = _parent[m] = node;
      _heap[1] = node++;
      _siftDown(1);
    } while (_heapLength >= 2);
    _heap[--heapMax] = _heap[1];

    _assignLengths(heapMax);
    code = _codes(Uint8List.sublistView(length, 0, maxCode + 1));

    dynamicBits = fixedBits = 0;
    for (var n = 0; n <= maxCode; n++) {
      if (frequency[n] == 0) continue;
      final extra = n >= spec.extraBase ? spec.extra[n - spec.extraBase] : 0;
      final isForced = n < 3 && forced & (1 << n) != 0;
      dynamicBits += frequency[n] * (length[n] + extra) - (isForced ? 1 : 0);
      if (spec.fixedLength.isEmpty) continue;
      final fixed = spec.fixedLength[n];
      fixedBits += frequency[n] * (fixed + extra) - (isForced ? fixed : 0);
    }
  }

  void _assignLengths(int heapMax) {
    final counts = Uint16List(_maxBits + 1);
    final maxLength = spec.maxLength;
    length[_heap[heapMax]] = 0;
    var overflow = 0;
    var h = heapMax + 1;
    for (; h < _heap.length; h++) {
      final n = _heap[h];
      var bits = length[_parent[n]] + 1;
      if (bits > maxLength) {
        bits = maxLength;
        overflow++;
      }
      length[n] = bits;
      if (n <= maxCode) counts[bits]++;
    }
    if (overflow == 0) return;
    do {
      var bits = maxLength - 1;
      while (counts[bits] == 0) {
        bits--;
      }
      counts[bits]--;
      counts[bits + 1] += 2;
      counts[maxLength]--;
      overflow -= 2;
    } while (overflow > 0);
    for (var bits = maxLength; bits != 0; bits--) {
      for (var n = counts[bits]; n != 0;) {
        final m = _heap[--h];
        if (m > maxCode) continue;
        length[m] = bits;
        n--;
      }
    }
  }
}

@internal
final class DeflateBitWriter {
  final _bytes = BytesBuilder();
  var _chunk = Uint8List(1 << 16);
  int _used = 0;
  int _buffer = 0;
  int _count = 0;

  void bits(int value, int length) {
    _buffer |= value << _count;
    _count += length;
    while (_count >= 8) {
      _byte(_buffer & 0xff);
      _buffer >>= 8;
      _count -= 8;
    }
  }

  void _byte(int value) {
    if (_used == _chunk.length) {
      _bytes.add(_chunk);
      _used = 0;
    }
    _chunk[_used++] = value;
  }

  void align() {
    if (_count > 0) bits(0, 8 - _count);
  }

  /// Body of a stored block: byte alignment, both length words, the bytes.
  void stored(Uint8List source, int start, int length) {
    align();
    bits(length, 16);
    bits(length ^ 0xffff, 16);
    for (var i = 0; i < length; i++) {
      _byte(source[start + i]);
    }
  }

  Uint8List takeBytes() {
    _bytes.add(Uint8List.sublistView(_chunk, 0, _used));
    _chunk = Uint8List(0);
    _used = 0;
    return _bytes.takeBytes();
  }
}
