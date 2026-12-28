import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/apple/mach_o_dylib_list.dart';

const _foundation =
    '/System/Library/Frameworks/Foundation.framework/Foundation';
const _swiftUi = '/System/Library/Frameworks/SwiftUI.framework/SwiftUI';
const _uiKit = '/System/Library/Frameworks/UIKit.framework/UIKit';
const _objc = '/usr/lib/libobjc.A.dylib';
const _core = '/usr/lib/swift/libswiftCore.dylib';
const _overlay = '/usr/lib/swift/libswiftFoundation.dylib';
const _darwin = '/usr/lib/swift/libswiftDarwin.dylib';
const _float = '/usr/lib/swift/libswift_Builtin_float.dylib';
const _engine = '@rpath/Flutter.framework/Flutter';

String? _noStub(String _) => null;

void main() {
  test('drops unused autolinked system libraries and keeps the rest', () {
    final result = matchAppleDylibList(
      _image([_foundation, _swiftUi, _uiKit, _engine, _core], {'_core': _core}),
      explicit: [_foundation, _uiKit],
      readStub: _noStub,
    )!;
    // UIKit is named by the project; the engine is not a system library.
    expect(_imports(result), [
      [_foundation, _uiKit, _core, _engine],
      {'_core': _core},
    ]);
  });

  test('orders explicit, autolinked, then previous libraries', () {
    final uses = {
      '_a': _engine,
      '_b': _overlay,
      '_c': _core,
      '_d': _swiftUi,
      '_e': _objc,
      '_f': _foundation,
    };
    final result = matchAppleDylibList(
      _image([_engine, _overlay, _core, _swiftUi, _objc, _foundation], uses),
      explicit: [_foundation, _objc],
      readStub: (name) => name == _overlay ? 'reexported-libraries:\n' : null,
    )!;
    expect(_imports(result), [
      [_foundation, _objc, _swiftUi, _core, _engine, _overlay],
      uses,
    ]);
    expect(
      matchAppleDylibList(
        result,
        explicit: [_foundation, _objc],
        readStub: (name) => name == _overlay ? 'reexported-libraries:\n' : null,
      ),
      isNull,
    );
  });

  test('a previous range excludes its end', () {
    String? stub(String name) => switch (name) {
      _float =>
        "current-version: 0\ncompatibility-version: 0\nsymbols: [ ' "
            r"$ld$previous$/usr/lib/swift/libswiftDarwin.dylib$$2$12.2$18.0$$', "
            "'_float' ]\n",
      _darwin => "symbols: [ '_darwin' ]\n",
      _ => null,
    };
    Uint8List? match(int minimumOs) => matchAppleDylibList(
      _image([_darwin], {'_float': _darwin}, minimumOs: minimumOs),
      explicit: const [],
      readStub: stub,
      movedSwiftLibraries: const [_darwin, _float],
    );
    expect(_imports(match(18 << 16)!), [
      [_float],
      {'_float': _float},
    ]);
    expect(match(17 << 16), isNull);
  });

  test('leaves signed and truncated images alone', () {
    final signed = _image([_swiftUi, _core], {'_c': _core}, signed: true);
    final whole = _image([_swiftUi, _core], {'_c': _core});
    for (final bytes in [signed, Uint8List.sublistView(whole, 0, 0x4010)]) {
      expect(
        matchAppleDylibList(bytes, explicit: const [], readStub: _noStub),
        isNull,
      );
    }
  });
}

/// An arm64 iOS executable with chained imports of [symbols] (name to
/// library).
Uint8List _image(
  List<String> libraries,
  Map<String, String> symbols, {
  int minimumOs = 15 << 16,
  bool signed = false,
}) {
  const linkedit = 0x4000;
  final bytes = Uint8List(linkedit + 0x1000);
  final data = ByteData.sublistView(bytes);
  void words(int offset, List<int> values) {
    for (final (index, value) in values.indexed) {
      data.setUint32(offset + index * 4, value, Endian.little);
    }
  }

  var cursor = MachOConstants.headerSize64;
  var count = 0;
  int command(int type, int size) {
    final start = cursor;
    words(start, [type, size]);
    cursor += size;
    count++;
    return start;
  }

  // One __TEXT section bounds the room for load commands.
  final text = command(MachOConstants.lcSegment64, 72 + 80);
  bytes.setAll(text + 8, '__TEXT'.codeUnits);
  words(text + 32, [linkedit, 0, 0, 0, linkedit, 0, 5, 5, 1, 0]);
  bytes
    ..setAll(text + 72, '__text'.codeUnits)
    ..setAll(text + 88, '__TEXT'.codeUnits);
  words(text + 104, [0x3000, 0, 16, 0, 0x3000]);
  words(command(MachOConstants.lcBuildVersion, 24) + 8, [2, minimumOs]);
  final fixups = command(0x80000034, 16);
  final table = command(MachOConstants.lcSymtab, 24);
  for (final name in libraries) {
    final start = command(0x0c, (24 + name.length + 8) & ~7);
    words(start + 8, [24]);
    bytes.setAll(start + 24, utf8.encode(name));
  }
  if (signed) command(0x1d, 16);

  final names = utf8.encode('\x00${symbols.keys.join('\x00')}\x00');
  final importsSize = symbols.length * 4;
  words(fixups + 8, [linkedit, 28 + importsSize + names.length]);
  words(linkedit, [0, 0, 28, 28 + importsSize, symbols.length, 1, 0]);
  bytes.setAll(linkedit + 28 + importsSize, names);
  const symbolStart = linkedit + 0x400;
  const strings = linkedit + 0x800;
  words(table + 8, [symbolStart, symbols.length, strings, names.length]);
  bytes.setAll(strings, names);
  var name = 1;
  for (final (index, entry) in symbols.entries.indexed) {
    final ordinal = libraries.indexOf(entry.value) + 1;
    words(linkedit + 28 + index * 4, [ordinal | name << 9]);
    words(symbolStart + index * 16, [name]);
    bytes[symbolStart + index * 16 + 4] = 1;
    bytes[symbolStart + index * 16 + 7] = ordinal;
    name += entry.key.length + 1;
  }
  words(0, [
    MachOConstants.magic64,
    MachOConstants.cpuTypeArm64,
    0,
    2,
    count,
    cursor - MachOConstants.headerSize64,
    0x80,
  ]);
  return bytes;
}

/// The libraries of [bytes], and the library of each import. The symbol table
/// must agree with the chained imports.
List<Object> _imports(Uint8List bytes) {
  final file = MachOFile.parse(bytes, invalid: fail);
  final data = file.data;
  final libraries = [
    for (final command in file.commands)
      if (command.type == 0x0c || command.type == 0x80000018)
        file.nullTerminatedString(
          command.offset + 24,
          command.offset + command.size,
          'name',
        ),
  ];
  final table = file.parseSymbolTable(
    file.commands.singleWhere((c) => c.type == MachOConstants.lcSymtab),
  );
  final result = <String, String>{};
  for (var i = 0; i < table.symbolCount; i++) {
    final ordinal = data.getUint32(0x4000 + 28 + i * 4, Endian.little) & 0xff;
    expect(bytes[table.symbolOffset + i * 16 + 7], ordinal);
    result[table.symbolName(i, table.symbolAt(i))] = libraries[ordinal - 1];
  }
  return [libraries, result];
}
