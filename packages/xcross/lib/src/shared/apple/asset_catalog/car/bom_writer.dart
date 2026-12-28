// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

/// The blocks of a tree reserved with [BomWriter.openTree].
@internal
final class BomTree {
  const BomTree({
    required this.tree,
    required this.page,
    required this.blockSize,
  });

  final int tree;
  final int page;
  final int blockSize;
}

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

  /// Reserves the blocks of an empty tree with [blockSize] pages. `actool`
  /// creates its trees before it adds any entries.
  BomTree openTree({int blockSize = 4096}) => BomTree(
    tree: addBlock(Uint8List(29)),
    page: addBlock(Uint8List(blockSize)),
    blockSize: blockSize,
  );

  /// Fills [tree] with [entries] (key bytes -> value bytes, already sorted by
  /// key).
  ///
  /// Entries that do not fit one page are split into chained leaf pages under
  /// branch pages, a real B+tree like `BOMTreeCommit` writes. With [bisect]
  /// the blocks follow the order `actool` inserts renditions in: the middle
  /// entry first, then each half the same way.
  void fillTree(
    BomTree tree,
    List<(Uint8List, Uint8List)> entries, {
    bool bisect = false,
  }) {
    final blocks = List.filled(entries.length, (0, 0));
    void insert(int i) {
      final (key, value) = entries[i];
      final keyIndex = addBlock(key);
      blocks[i] = (addBlock(value), keyIndex);
    }

    void insertHalves(int start, int end) {
      if (start >= end) return;
      final middle = start + (end - start) ~/ 2;
      insert(middle);
      insertHalves(start, middle);
      insertHalves(middle + 1, end);
    }

    if (bisect) {
      insertHalves(0, entries.length);
    } else {
      for (var i = 0; i < entries.length; i++) {
        insert(i);
      }
    }
    final lengths = {for (final (key, _) in entries) key.length};
    _writePages(
      tree,
      blocks,
      inlineKeys: false,
      keySize: lengths.length == 1 ? lengths.single : null,
    );
  }

  /// Adds a BOM tree with inline `u32` [entries] keys (sorted ascending),
  /// as CoreUI's `BITMAPKEYS` uses, and returns its `tree` block index.
  int addInlineTree(List<(int, Uint8List)> entries, {int blockSize = 1024}) {
    final tree = openTree(blockSize: blockSize);
    _writePages(
      tree,
      [for (final (key, value) in entries) (addBlock(value), key)],
      inlineKeys: true,
      keySize: 0,
    );
    return tree.tree;
  }

  /// [entries] are `(value block, key)` pairs. Pages repeat keys that all have
  /// the same [keySize] after their entries, and are larger by as much.
  void _writePages(
    BomTree tree,
    List<(int, int)> entries, {
    required bool inlineKeys,
    required int? keySize,
  }) {
    final blockSize = tree.blockSize;
    final count = entries.length;
    final capacity = (blockSize - 12) ~/ 8;
    Uint8List page(int keys) => Uint8List(blockSize + keys * (keySize ?? 0));
    final leafCount = count == 0 ? 1 : (count + capacity - 1) ~/ capacity;
    final leaves = [
      tree.page,
      for (var i = 1; i < leafCount; i++) addBlock(Uint8List(0)),
    ];
    // (page block, last key) per page of the current level.
    var level = <(int, int)>[];
    for (final (l, leafIndex) in leaves.indexed) {
      final first = l * capacity;
      final n = count - first < capacity ? count - first : capacity;
      final bytes = _blocks[leafIndex] = page(n);
      final data = ByteData.sublistView(bytes)
        ..setUint16(0, 1) // isLeaf
        ..setUint16(2, n)
        ..setUint32(4, l + 1 < leaves.length ? leaves[l + 1] : 0) // forward
        ..setUint32(8, l > 0 ? leaves[l - 1] : 0); // backward
      var lastKey = 0;
      for (var i = 0; i < n; i++) {
        final (value, key) = entries[first + i];
        data
          ..setUint32(12 + i * 8, value)
          ..setUint32(16 + i * 8, key);
        if (keySize != null && !inlineKeys) {
          bytes.setAll(16 + n * 8 + i * keySize, _blocks[key]);
        }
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
        final bytes = page(children.length - 1);
        final data = ByteData.sublistView(bytes)
          ..setUint16(0, 0) // branch
          ..setUint16(2, children.length - 1);
        for (final (i, (child, lastKey)) in children.indexed) {
          data
            ..setUint32(12 + i * 8, child)
            ..setUint32(16 + i * 8, i == children.length - 1 ? 0 : lastKey);
          if (keySize != null && !inlineKeys && i < children.length - 1) {
            bytes.setAll(
              8 + children.length * 8 + i * keySize,
              _blocks[lastKey],
            );
          }
        }
        next.add((addBlock(bytes), children.last.$2));
      }
      level = next;
    }
    ByteData.sublistView(_blocks[tree.tree])
      ..setUint32(0, 0x74726565) // 'tree'
      ..setUint32(4, 1)
      ..setUint32(8, level.single.$1)
      ..setUint32(12, blockSize)
      ..setUint32(16, count)
      ..setUint8(20, inlineKeys ? 1 : 0)
      ..setUint32(21, keySize ?? 0xFFFFFFFF);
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

    // The table has room for 256 blocks and grows by 8.
    final slots = addresses.length < 256 ? 256 : (addresses.length + 7) & ~7;
    final index = BytesBuilder()..add(_u32(slots));
    for (final (address, length) in addresses) {
      index
        ..add(_u32(address))
        ..add(_u32(length));
    }
    index
      ..add(Uint8List((slots - addresses.length) * 8))
      ..add(Uint8List(20)); // empty free list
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
