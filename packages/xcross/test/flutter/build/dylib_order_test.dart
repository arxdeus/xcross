import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/build/internal/native_asset_linkage.dart';

const _a = '/usr/lib/libA.dylib';
const _b = '@rpath/LongFramework.framework/LongFramework';
const _c = '/usr/lib/libC.dylib';
const _original = [_a, _b, _c];
const _rotated = [_c, _a, _b];
const _bind = 0x8000;
const _lazy = _bind + 32;
const _symbols = _lazy + 64;
const _strings = _symbols + 48;

void main() {
  const engine = '@rpath/Flutter.framework/Flutter';
  const foundation =
      '/System/Library/Frameworks/Foundation.framework/Foundation';
  const core =
      '/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation';
  const objc = '/usr/lib/libobjc.A.dylib';
  const system = '/usr/lib/libSystem.B.dylib';
  const swift = '/usr/lib/swift/libswiftSwiftOnoneSupport.dylib';
  const late = '/usr/lib/swift/libswiftFoundation.dylib';
  test(
    'sorts automatic SDK inputs separately from explicit products and late overlays',
    () {
      const names = [
        _b,
        foundation,
        core,
        objc,
        system,
        engine,
        _a,
        swift,
        _c,
        late,
      ];
      const expected = [
        _b,
        foundation,
        objc,
        system,
        core,
        _a,
        _c,
        swift,
        engine,
        late,
      ];
      expect(flutterRunnerLinkOrder(names), expected);
      expect(flutterRunnerLinkOrder(expected), expected);
      final bytes = _image(names: names);
      expect(orderFlutterRunnerDylibs(bytes), isTrue);
      expect(bytes, orderedEquals(_image(names: expected)));
      expect(orderFlutterRunnerDylibs(bytes), isFalse);
      expect(orderSwiftPmRuntimeDylibs(bytes), isFalse);
    },
  );
  test(
    'keeps opaque plugin inputs in place and leaves Swift products alone',
    () {
      const names = [foundation, core, objc, system, engine, _b, swift];
      expect(flutterRunnerLinkOrder(names), names);
      final bytes = _image(
        type: 6,
        names: [_a, _b, _c, system, core, objc, foundation, swift],
      );
      expect(orderSwiftPmRuntimeDylibs(bytes), isFalse);
    },
  );
  test('native product keeps dynamic lookup and special ordinals', () {
    Uint8List fixture(List<String> tail) =>
        _image(type: 6, names: [_a, _b, _c, system, core, ...tail])
          ..[_symbols + 7] = 0xfe
          ..[_bind + 3] = 0x3e;
    final bytes = fixture([objc, foundation]);
    expect(orderSwiftPmRuntimeDylibs(bytes), isTrue);
    expect(bytes, orderedEquals(fixture([foundation, objc])));
    expect(orderSwiftPmRuntimeDylibs(bytes), isFalse);
  });
  for (final type in [2, 6]) {
    test(
      'rotates complete commands and remaps eager, lazy and nlist ordinals for filetype $type',
      () {
        final bytes = _image(type: type);
        expect(reorderClassicDylibs(bytes, _rotated), isTrue);
        expect(bytes, orderedEquals(_image(type: type, names: _rotated)));
        expect(reorderClassicDylibs(bytes, _rotated), isFalse);
        expect(reorderClassicDylibs(bytes, _original), isTrue);
        expect(bytes, orderedEquals(_image(type: type)));
      },
    );
  }
  test('preserves two-byte ULEB ordinals in a nonzero-offset view', () {
    final names = [
      _a,
      _c,
      for (var i = 0; i < 125; i++) '/usr/lib/lib$i.dylib',
      _b,
      '/usr/lib/libLast.dylib',
    ];
    final order = [...names.take(127), names.last, _b];
    final original = _image(names: names);
    final backing = Uint8List.fromList([42, ...original, 43]);
    final view = Uint8List.sublistView(backing, 1, 1 + original.length);
    expect(reorderClassicDylibs(view, order), isTrue);
    expect(backing, orderedEquals([42, ..._image(names: order), 43]));
  });
  void unchanged(
    String reason,
    Uint8List bytes, [
    List<String> order = _rotated,
  ]) {
    test('returns false without edits: $reason', () {
      final before = Uint8List.fromList(bytes);
      expect(reorderClassicDylibs(bytes, order), isFalse);
      expect(bytes, orderedEquals(before));
    });
  }

  unchanged('identity', _image(), _original);
  unchanged('missing name', _image(), [_b, _a]);
  unchanged('duplicate name', _image(), [_b, _a, _b]);
  unchanged('basename instead of install name', _image(), [
    _c,
    'libA.dylib',
    _b,
  ]);
  unchanged('export trie with reexport flag', _image(reexport: true));
  unchanged('reexport load', _image(extraCommand: 0x8000001f));
  unchanged('signed', _image(extraCommand: 0x1d));
  unchanged('chained fixups', _image(extraCommand: 0x80000034));
  unchanged('noncontiguous dependency commands', _image(split: true));
  unchanged('flat namespace', _image()..[24] = 0);
  unchanged('zero command size', _image()..[36] = 0);
  unchanged('truncated linkedit', _image().sublist(0, _strings));
  unchanged('invalid lazy opcode', _image()..[_lazy + 10] = 0xf0);
  unchanged('invalid nlist ordinal', _image()..[_symbols + 39] = 4);
  final sixteen = [
    ..._original,
    for (var i = 0; i < 13; i++) '/usr/lib/lib$i.dylib',
  ];
  unchanged('immediate would need ULEB', _image(names: sixteen), [
    ...sixteen.skip(1),
    _a,
  ]);
  final many = [
    ..._original,
    for (var i = 0; i < 125; i++) '/usr/lib/lib$i.dylib',
  ];
  unchanged('ULEB would grow', _image(names: many), [_a, ...many.skip(2), _b]);
}

Uint8List _image({
  List<String> names = _original,
  int type = 2,
  int? extraCommand,
  bool split = false,
  bool reexport = false,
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
  words(command(0x32, 24) + 8, [2, 0x0f0100, 0x120000]);
  if (type == 6) library(0xd, '@rpath/Test.dylib');
  for (final name in names) {
    library(name == _a ? 0x80000018 : 0xc, name);
    if (split && name == _a) command(0x1b, 24);
  }
  int ordinal(String name) => names.indexOf(name) + 1;
  final b = ordinal(_b);
  final eager = [
    0x51,
    0x71,
    0,
    0x10 | ordinal(_a),
    0x41,
    ...'_a'.codeUnits,
    0,
    0x90,
    0,
  ];
  final lazy = [
    0x71,
    8,
    0x20,
    if (b >= 128) ...[(b & 127) | 128, b >> 7] else b,
    0x40,
    ...'_b'.codeUnits,
    0,
    0x90,
    0,
    0x71,
    16,
    0x10 | ordinal(_c),
    0x40,
    ...'_c'.codeUnits,
    0,
    0x90,
    0,
  ];
  bytes.setAll(_bind, eager);
  bytes.setAll(_lazy, lazy);
  final info = command(0x80000022, 48);
  words(info + 16, [_bind, eager.length]);
  words(info + 32, [_lazy, lazy.length]);
  if (reexport) {
    bytes.setAll(_lazy + 40, [3, 8, 1, 0, 0]);
    words(info + 40, [_lazy + 40, 5]);
  }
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

  symbol(0, '_a', ordinal(_a), weak: true);
  symbol(1, '_b', b);
  symbol(2, '_c', ordinal(_c));
  if (extraCommand != null) {
    words(command(extraCommand, 16) + 8, [_strings + 32, 32]);
  }
  words(0, [0xfeedfacf, 0x0100000c, 0, type, count, cursor - 32, 0x80]);
  return bytes;
}
