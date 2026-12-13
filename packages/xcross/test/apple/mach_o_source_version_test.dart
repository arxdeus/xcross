// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/mach_o_source_version.dart';

const _build = 32 + 152;
const _uuid = _build + 32;
const _end = _uuid + 24 + 24;

Uint8List _fixture() {
  final bytes = Uint8List(_end + 64);
  final data = ByteData.sublistView(bytes);
  void put(int offset, int value) =>
      data.setUint32(offset, value, Endian.little);
  put(0, 0xfeedfacf);
  put(4, 0x0100000c);
  put(12, 2);
  put(16, 4);
  put(20, _end - 32);
  put(32, 0x19);
  put(36, 152);
  bytes.setAll(40, '__TEXT'.codeUnits);
  put(64, _end + 32);
  put(80, _end + 32);
  put(96, 1);
  bytes.setAll(104, '__text'.codeUnits);
  bytes.setAll(120, '__TEXT'.codeUnits);
  put(136, _end + 16);
  put(144, 16);
  put(152, _end + 16);
  put(_build, 0x32);
  put(_build + 4, 32);
  put(_build + 8, 2);
  put(_build + 20, 1);
  put(_build + 24, 3);
  put(_build + 28, 0x170000);
  put(_uuid, 0x1b);
  put(_uuid + 4, 24);
  bytes.fillRange(_uuid + 8, _uuid + 24, 0xab);
  put(_end - 24, 2);
  put(_end - 20, 24);
  put(_end - 16, _end + 32);
  put(_end - 12, 1);
  put(_end - 8, _end + 48);
  put(_end - 4, 16);
  bytes.fillRange(_end + 16, bytes.length, 0xcd);
  return bytes;
}

void _reject(Uint8List bytes) {
  final before = bytes.sublist(0);
  expect(emitDefaultSourceVersion(bytes), isFalse);
  expect(bytes, orderedEquals(before));
}

void main() {
  for (final type in [2, 6]) {
    test('type $type inserts once and preserves every other byte', () {
      final bytes = _fixture()..[12] = type;
      final expected = <int>[
        ...bytes.take(_uuid),
        0x2a,
        0,
        0,
        0,
        16,
        ...List.filled(11, 0),
        ...bytes.getRange(_uuid, _end),
        ...bytes.skip(_end + 16),
      ];
      expected[16]++;
      expected[20] += 16;
      expect(emitDefaultSourceVersion(bytes), isTrue);
      expect(bytes, orderedEquals(expected));
      bytes[_uuid + 8] = 5;
      _reject(bytes);
    });
  }
  test(
    'orders dylib metadata without changing ordinals or search priority',
    () {
      const path = 0x8000001c;
      const weak = 0x80000018;
      const types = [0x2c, path, path, 0xd, 0x32, 0xc, weak, 0xc];
      final end = _build + types.length * 32;
      final bytes = Uint8List(end + 48)..setAll(0, _fixture().take(_build));
      final data = ByteData.sublistView(bytes);
      void put(int offset, int value) =>
          data.setUint32(offset, value, Endian.little);
      put(12, 6);
      put(16, 1 + types.length);
      put(20, end - 32);
      put(64, bytes.length);
      put(80, bytes.length);
      put(136, end + 16);
      put(152, end + 16);
      for (final (index, type) in types.indexed) {
        final offset = _build + index * 32;
        if (type == 0x32) {
          bytes.setRange(offset, offset + 32, _fixture(), _build);
        } else {
          put(offset, type);
          put(offset + 4, 32);
          put(offset + 8, 24);
          bytes[offset + 24] = 65 + index;
        }
      }
      bytes.fillRange(end + 16, bytes.length, 0xca);
      final original = bytes.sublist(0);
      expect(emitDefaultSourceVersion(bytes), isTrue);
      var current = _build;
      for (final index in [3, 4, -1, 0, 5, 6, 7, 1, 2]) {
        if (index == -1) {
          expect(data.getUint32(current, Endian.little), 0x2a);
          current += 16;
        } else {
          final begin = _build + 32 * index;
          expect(
            bytes.sublist(current, current + 32),
            original.sublist(begin, begin + 32),
          );
          current += 32;
        }
      }
      expect(bytes.skip(current), everyElement(0xca));
      _reject(bytes);
    },
  );

  for (final (label, offset, value) in [
    ('fat', 0, 0xcafebabe),
    ('wrong cpu', 4, 7),
    ('object', 12, 1),
    ('bad count', 16, 5),
    ('bad size', 36, 0),
    ('no text', 40, 0),
    ('bad sections', 96, 2),
    ('wrong segment', 120, 0),
    ('short slack', 152, _end + 15),
    ('missing build', _build, 0x99),
    ('simulator', _build + 8, 7),
    ('bad tools', _build + 20, 2),
    ('signed', _uuid, 0x1d),
    ('duplicate build', _uuid, 0x32),
    ('symbol overlap', _end - 16, _end),
    ('nonzero padding', _end + 12, 0xff000000),
  ]) {
    test('rejects $label without writes', () {
      final bytes = _fixture();
      ByteData.sublistView(bytes).setUint32(offset, value, Endian.little);
      _reject(bytes);
    });
  }
  test('rejects truncated images', () {
    final bytes = _fixture();
    for (var i = 0; i < bytes.length; i++) {
      _reject(Uint8List.sublistView(bytes, 0, i));
    }
  });
}
