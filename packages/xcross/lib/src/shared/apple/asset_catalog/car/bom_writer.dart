// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

/// Writes a `BOMStore` file: Apple's Bill of Materials container that
/// `Assets.car` is built on. All integers are big-endian.
///
/// The store is a list of numbered blocks plus a table of named variables
/// that point at blocks. Block 0 is always the null block.
@internal
final class BomWriter {
  final List<Uint8List> _blocks = [Uint8List(0)];
  final List<(String, int)> _variables = [];

  /// Adds a raw block and returns its index.
  int addBlock(Uint8List data) {
    _blocks.add(data);
    return _blocks.length - 1;
  }

  /// Names [blockIndex] as variable [name].
  void addVariable(String name, int blockIndex) =>
      _variables.add((name, blockIndex));

  /// Adds a BOM tree holding [entries] (key bytes -> value bytes, already
  /// sorted by key) and returns the index of its `tree` block.
  ///
  /// Entries that do not fit one [blockSize] page are split into chained
  /// leaf pages under branch pages, a real B+tree like `BOMTreeCommit`
  /// writes.
  int addTree(List<(Uint8List, Uint8List)> entries, {int blockSize = 4096}) {
    // The same value object (e.g. one icon bitmap used for iPhone and iPad)
    // is stored once and referenced by every key that maps to it.
    final shared = Map<Uint8List, int>.identity();
    return _addTree(
      entries.length,
      blockSize: blockSize,
      inlineKeys: false,
      // actool stores the common key length here (or 0xFFFFFFFF when
      // lengths vary), but CoreUI then fails to find xcross' renditions, so
      // the field stays 0 like BOM's default.
      keySize: 0,
      entry: (i) {
        final (key, value) = entries[i];
        final keyIndex = addBlock(key);
        return (shared[value] ??= addBlock(value), keyIndex);
      },
    );
  }

  /// Adds a BOM tree with inline `u32` [entries] keys (sorted ascending),
  /// as CoreUI's `BITMAPKEYS` uses, and returns its `tree` block index.
  int addInlineTree(List<(int, Uint8List)> entries, {int blockSize = 1024}) =>
      _addTree(
        entries.length,
        blockSize: blockSize,
        inlineKeys: true,
        keySize: 0,
        entry: (i) => (addBlock(entries[i].$2), entries[i].$1),
      );

  int _addTree(
    int count, {
    required int blockSize,
    required bool inlineKeys,
    required int keySize,
    required (int, int) Function(int index) entry,
  }) {
    final capacity = (blockSize - 12) ~/ 8;
    final leafCount = count == 0 ? 1 : (count + capacity - 1) ~/ capacity;
    final leaves = [
      for (var i = 0; i < leafCount; i++) addBlock(Uint8List(blockSize)),
    ];
    // (page block, last key) per page of the current level.
    var level = <(int, int)>[];
    for (final (l, leafIndex) in leaves.indexed) {
      final first = l * capacity;
      final n = count - first < capacity ? count - first : capacity;
      final data = ByteData.sublistView(_blocks[leafIndex])
        ..setUint16(0, 1) // isLeaf
        ..setUint16(2, n)
        ..setUint32(4, l + 1 < leaves.length ? leaves[l + 1] : 0) // forward
        ..setUint32(8, l > 0 ? leaves[l - 1] : 0); // backward
      var lastKey = 0;
      for (var i = 0; i < n; i++) {
        final (value, key) = entry(first + i);
        data
          ..setUint32(12 + i * 8, value)
          ..setUint32(16 + i * 8, key);
        lastKey = key;
      }
      level.add((leafIndex, lastKey));
    }
    while (level.length > 1) {
      final next = <(int, int)>[];
      for (var first = 0; first < level.length; first += capacity) {
        final children = level.sublist(
          first,
          first + capacity < level.length ? first + capacity : level.length,
        );
        final page = Uint8List(blockSize);
        final data = ByteData.sublistView(page)
          ..setUint16(0, 0) // branch
          ..setUint16(2, children.length - 1);
        for (final (i, (child, lastKey)) in children.indexed) {
          data
            ..setUint32(12 + i * 8, child)
            ..setUint32(16 + i * 8, i == children.length - 1 ? 0 : lastKey);
        }
        next.add((addBlock(page), children.last.$2));
      }
      level = next;
    }
    final tree = Uint8List(29);
    ByteData.sublistView(tree)
      ..setUint32(0, 0x74726565) // 'tree'
      ..setUint32(4, 1)
      ..setUint32(8, level.single.$1)
      ..setUint32(12, blockSize)
      ..setUint32(16, count)
      ..setUint8(20, inlineKeys ? 1 : 0)
      ..setUint32(21, keySize);
    return addBlock(tree);
  }

  Uint8List build() {
    final out = BytesBuilder(copy: false);
    const headerSize = 512;
    var offset = headerSize;
    final addresses = <(int, int)>[];
    final dataParts = <Uint8List>[];
    for (final block in _blocks) {
      if (block.isEmpty) {
        addresses.add((0, 0));
        continue;
      }
      addresses.add((offset, block.length));
      final padded = (block.length + 15) & ~15;
      final part = Uint8List(padded)..setRange(0, block.length, block);
      dataParts.add(part);
      offset += padded;
    }

    final varsBuilder = BytesBuilder()..add(_u32(_variables.length));
    for (final (name, index) in _variables) {
      final nameBytes = Uint8List.fromList(name.codeUnits);
      varsBuilder
        ..add(_u32(index))
        ..addByte(nameBytes.length)
        ..add(nameBytes);
    }
    final vars = varsBuilder.toBytes();
    final varsOffset = offset;
    offset += (vars.length + 15) & ~15;

    final index = BytesBuilder()..add(_u32(addresses.length));
    for (final (address, length) in addresses) {
      index
        ..add(_u32(address))
        ..add(_u32(length));
    }
    index.add(_u32(0)); // empty free list
    final indexBytes = index.toBytes();
    final indexOffset = offset;

    final header = Uint8List(headerSize);
    header.setRange(0, 8, 'BOMStore'.codeUnits);
    ByteData.sublistView(header)
      ..setUint32(8, 1)
      ..setUint32(12, addresses.where((a) => a.$2 != 0).length)
      ..setUint32(16, indexOffset)
      ..setUint32(20, indexBytes.length)
      ..setUint32(24, varsOffset)
      ..setUint32(28, vars.length);

    out.add(header);
    dataParts.forEach(out.add);
    out
      ..add(vars)
      ..add(Uint8List(((vars.length + 15) & ~15) - vars.length))
      ..add(indexBytes);
    return out.toBytes();
  }

  static Uint8List _u32(int value) =>
      Uint8List(4)..buffer.asByteData().setUint32(0, value);
}
