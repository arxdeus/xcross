// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/build/internal/aot_symbol_table.dart';

const _le = Endian.little;

Uint8List _fixture() {
  final bytes = Uint8List(512);
  ByteData.sublistView(bytes)
    ..setUint32(0, 0xfeedfacf, _le)
    ..setUint32(4, 0x0100000c, _le)
    ..setUint32(12, 6, _le)
    ..setUint32(16, 3, _le)
    ..setUint32(20, 112, _le)
    ..setUint32(32, 0x19, _le)
    ..setUint32(36, 72, _le)
    ..setUint64(72, 152, _le)
    ..setUint64(80, 360, _le)
    ..setUint32(104, 2, _le)
    ..setUint32(108, 24, _le)
    ..setUint32(112, 152, _le)
    ..setUint32(116, 2, _le)
    ..setUint32(120, 184, _le)
    ..setUint32(124, 8, _le)
    ..setUint32(128, 0x1d, _le)
    ..setUint32(132, 16, _le)
    ..setUint32(136, 192, _le)
    ..setUint32(140, 320, _le)
    ..setUint32(152, 2, _le)
    ..setUint8(156, 15)
    ..setUint32(168, 5, _le)
    ..setUint8(172, 15);
  return bytes
    ..setRange(40, 50, '__LINKEDIT'.codeUnits)
    ..setRange(184, 192, ' \x00_a\x00_b\x00'.codeUnits)
    ..fillRange(192, 512, 0xab);
}

void main() {
  test(
    'realigns stripped external symbol strings and the signature boundary',
    () {
      final bytes = AotSymbolTable.prepare(_fixture());
      final data = ByteData.sublistView(bytes);
      expect(data.getUint32(152, _le), 4);
      expect(data.getUint32(168, _le), 7);
      expect(data.getUint32(124, _le), 16);
      expect(data.getUint32(136, _le), 208);
      expect(data.getUint32(140, _le), 304);
      expect(bytes.sublist(184, 194), [0, 0, 0, 0, 95, 97, 0, 95, 98, 0]);
      expect(bytes.sublist(194, 208), everyElement(0));
      expect(bytes.skip(208), everyElement(0xab));
      expect(AotSymbolTable.prepare(bytes), AotSymbolTable.prepare(_fixture()));
    },
  );
  test('unsupported tables and incomplete files remain untouched', () {
    for (final (offset, value) in [
      (12, 2),
      (124, 255),
      (136, 180),
      (152, 0),
      (168, 8),
      (172, 0),
      (191, 1),
    ]) {
      final bytes = _fixture()..[offset] = value;
      expect(
        AotSymbolTable.prepare(bytes),
        _fixture()..[offset] = value,
        reason: 'byte $offset',
      );
    }
    expect(AotSymbolTable.prepare(Uint8List(1)), [0]);
  });
}
