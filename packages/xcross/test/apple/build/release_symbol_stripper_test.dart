// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/build/release_symbol_stripper.dart';

import '../support/linkable_macho_fixture.dart';

@internal
void main() {
  Uint8List binary(int symbolType) {
    const symbols = 64;
    final bytes = Uint8List(symbols + 16 + 8);
    final data = ByteData.sublistView(bytes);
    void u32(int offset, int value) =>
        data.setUint32(offset, value, Endian.little);
    u32(0, 0xfeedfacf);
    u32(4, 0x0100000c);
    u32(12, 2);
    u32(16, 1);
    u32(20, 24);
    u32(32, 2);
    u32(36, 24);
    u32(40, symbols);
    u32(44, 1);
    u32(48, symbols + 16);
    u32(52, 8);
    bytes[symbols + 4] = symbolType;
    return bytes;
  }

  test('only a binary with object file stabs has a debug map', () {
    expect(ReleaseSymbolStripper.hasDebugMap(binary(0x66)), isTrue);
    expect(ReleaseSymbolStripper.hasDebugMap(binary(0x0f)), isFalse);
    expect(ReleaseSymbolStripper.hasDebugMap(linkableMachO()), isFalse);
    expect(ReleaseSymbolStripper.hasDebugMap(Uint8List(4)), isFalse);
  });
}
