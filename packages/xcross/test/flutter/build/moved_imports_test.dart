// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/build/internal/native_asset_linkage.dart';

const _new = '/usr/lib/swift/libswiftNew.dylib';
const _old = '/usr/lib/swift/libswiftOld.dylib';
const _stub = r'''
--- !tapi-tbd
tbd-version: 4
targets: [ arm64-ios ]
install-name: /usr/lib/swift/libswiftNew.dylib
exports:
  - targets: [ arm64-ios ]
    symbols: [ _move, _stay, _other, '$ld$previous$/usr/lib/swift/libswiftOld.dylib$$2$12.2$16.0$_move$' ]
...
''';
const _bind = 0x8000;
const _symbols = _bind + 64;
const _strings = _symbols + 48;
const _moveOpcode = _bind + 4;
const _moveDesc = _symbols + 6;

int _restore(Uint8List bytes, [String? stub = _stub]) =>
    restoreMovedWeakImports(
      bytes,
      readStub: (name) => name == _new ? stub : null,
    );

void main() {
  test('restores only the moved bind and nlist weak bits once', () {
    final bytes = _runner();
    expect(bytes[_moveOpcode], 0x40);
    expect(bytes[_moveDesc], 0);
    final expected = Uint8List.fromList(bytes)
      ..[_moveOpcode] = 0x41
      ..[_moveDesc] = 0x40;
    expect(_restore(bytes), 1);
    expect(bytes, orderedEquals(expected));
    expect(_restore(bytes), 0);
    expect(bytes, orderedEquals(expected));
  });

  void unchanged(String reason, Uint8List bytes, [String? stub = _stub]) {
    test('leaves Runner unchanged: $reason', () {
      final before = Uint8List.fromList(bytes);
      expect(_restore(bytes, stub), 0);
      expect(bytes, orderedEquals(before));
    });
  }

  unchanged(
    'inconsistent provider in bind stream',
    _runner()..[_bind + 3] = 0x11,
  );
  unchanged('strong declaring library', _runner(weakLoad: false));
  unchanged('no remaining weak bindings', _runner(weakStay: false));
  unchanged('zero live binds', _runner(stayBind: [0xc0, 0, 0]));
  unchanged('overlong ordinal', _runner(stayOrdinal: [0x20, 0x81, 0x80, 0]));
  unchanged('signed', _runner(extraCommand: 0x1d));
  unchanged('chained fixups', _runner(extraCommand: 0x80000034));
  unchanged('simulator', _runner(platform: 7));
  unchanged('flat namespace', _runner()..[24] = 0);
  unchanged('truncated linkedit', _runner().sublist(0, _symbols));
  unchanged('invalid load command size', _runner()..[36] = 0);
  unchanged('missing stub', _runner(), null);
  unchanged(
    'different provider',
    _runner(),
    _stub.replaceAll(_old, '/usr/lib/libOther.dylib'),
  );
  unchanged(
    'outside previous range',
    _runner(),
    _stub.replaceAll('16.0', '15.0'),
  );
}

Uint8List _runner({
  bool weakLoad = true,
  bool weakStay = true,
  List<int> stayBind = const [0x90],
  List<int> stayOrdinal = const [0x11],
  int? extraCommand,
  int platform = 2,
}) {
  final bytes = Uint8List(_strings + 64);
  final data = ByteData.sublistView(bytes);
  void words(int start, List<int> values) {
    var at = start;
    for (final value in values) {
      data.setUint32(at, value, Endian.little);
      at += 4;
    }
  }

  var cursor = 32;
  var count = 0;
  int command(int type, int size) {
    final start = cursor;
    words(start, [type, size]);
    count++;
    cursor += size;
    return start;
  }

  void segment(String name, int offset, int size, int protection) {
    final at = command(0x19, 72);
    bytes.setAll(at + 8, name.codeUnits);
    words(at + 24, [
      offset,
      1,
      0x4000,
      0,
      offset,
      0,
      size,
      0,
      protection,
      protection,
    ]);
  }

  void library(int type, String name) {
    final at = command(type, (24 + name.length + 8) & ~7);
    words(at + 8, [24]);
    bytes.setAll(at + 24, name.codeUnits);
  }

  segment('__TEXT', 0, 0x4000, 5);
  segment('__DATA', 0x4000, 0x4000, 3);
  segment('__LINKEDIT', _bind, bytes.length - _bind, 1);
  words(command(0x32, 24) + 8, [platform, 0x0f0100, 0x120000]);
  library(weakLoad ? 0x80000018 : 0xc, _new);
  library(0xc, _old);

  final binds = <int>[
    0x51,
    0x71,
    0,
    0x12,
    0x40,
    ...'_move'.codeUnits,
    0,
    0x90,
    0x40,
    ...'_old'.codeUnits,
    0,
    0x90,
    ...stayOrdinal,
    if (weakStay) 0x41 else 0x40,
    ...'_stay'.codeUnits,
    0,
    ...stayBind,
    0,
  ];
  bytes.setAll(_bind, binds);
  words(command(0x80000022, 48) + 16, [_bind, binds.length]);
  words(command(2, 24) + 8, [_symbols, 3, _strings, 32]);
  var index = 1;
  void symbol(int slot, String name, int ordinal, {bool weak = false}) {
    final at = _symbols + slot * 16;
    words(at, [index]);
    bytes[at + 4] = 1;
    bytes[at + 6] = weak ? 0x40 : 0;
    bytes[at + 7] = ordinal;
    bytes.setAll(_strings + index, name.codeUnits);
    index += name.length + 1;
  }

  symbol(0, '_move', 2);
  symbol(1, '_old', 2);
  symbol(2, '_stay', 1, weak: weakStay);
  if (extraCommand != null) {
    words(command(extraCommand, 16) + 8, [_strings + 32, 32]);
  }
  words(0, [0xfeedfacf, 0x0100000c, 0, 2, count, cursor - 32, 0x80]);
  return bytes;
}
