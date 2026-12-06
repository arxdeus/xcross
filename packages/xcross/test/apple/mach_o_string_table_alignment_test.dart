import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/mach_o_string_table_alignment.dart';

const _linkedit = 0x200;
const _symbols = _linkedit;
const _indirect = _linkedit + 0x10;
const _strings = _indirect + 12;
const _signature = _linkedit + 0x30;

/// A thin arm64 dylib laid out like `rust-objcopy` output: one symbol, three
/// indirect entries, so the string pool starts 4 bytes past an 8-byte
/// boundary, then a 16-byte-aligned code signature.
Uint8List _machO({required List<int> pool, int strings = _strings}) {
  final bytes = Uint8List(_signature + 16);
  final data = ByteData.sublistView(bytes);
  void u32(int at, int value) => data.setUint32(at, value, Endian.little);
  void u64(int at, int value) => data.setUint64(at, value, Endian.little);
  u32(0, 0xFEEDFACF);
  u32(4, 0x0100000C);
  u32(12, 0x6);
  u32(16, 4);
  u32(20, 72 + 24 + 80 + 16);
  var at = 32;
  u32(at, 0x19);
  u32(at + 4, 72);
  bytes.setRange(at + 8, at + 18, ascii.encode('__LINKEDIT'));
  u64(at + 40, _linkedit);
  u64(at + 48, bytes.length - _linkedit);
  at += 72;
  u32(at, 0x2);
  u32(at + 4, 24);
  u32(at + 8, _symbols);
  u32(at + 12, 1);
  u32(at + 16, strings);
  u32(at + 20, pool.length);
  at += 24;
  u32(at, 0xB);
  u32(at + 4, 80);
  u32(at + 56, _indirect);
  u32(at + 60, 3);
  at += 80;
  u32(at, 0x1D);
  u32(at + 4, 16);
  u32(at + 8, _signature);
  u32(at + 12, 16);
  u32(_symbols, 1);
  bytes.setRange(strings, strings + pool.length, pool);
  bytes.fillRange(_signature, _signature + 16, 0xEE);
  return bytes;
}

({int offset, int size}) _table(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  const symtab = 32 + 72;
  return (
    offset: data.getUint32(symtab + 16, Endian.little),
    size: data.getUint32(symtab + 20, Endian.little),
  );
}

void main() {
  Never invalid(String message) => throw StateError(message);
  final names = [0, ...ascii.encode('_foo'), 0, ...ascii.encode('_bar'), 0];

  test('moves a 4-byte aligned string pool into the gap before the '
      'signature', () {
    final pool = [...names, 0, 0, 0, 0, 0];
    final bytes = _machO(pool: pool);
    expect(
      MachOStringTableAlignment.isMisaligned(bytes, invalid: invalid),
      isTrue,
    );

    expect(MachOStringTableAlignment.align(bytes, invalid: invalid), isTrue);

    final table = _table(bytes);
    expect(table, (offset: _strings + 4, size: pool.length));
    expect(bytes.sublist(table.offset, table.offset + table.size), pool);
    expect(bytes.sublist(_strings, table.offset), [0, 0, 0, 0]);
    expect(bytes.sublist(_signature), List.filled(16, 0xEE));
    expect(
      MachOStringTableAlignment.isMisaligned(bytes, invalid: invalid),
      isFalse,
    );
    expect(MachOStringTableAlignment.align(bytes, invalid: invalid), isFalse);
  });

  test('drops trailing padding when the pool ends at the signature', () {
    final pool = [...names, ...List.filled(_signature - _strings - 11, 0)];
    final bytes = _machO(pool: pool);

    expect(MachOStringTableAlignment.align(bytes, invalid: invalid), isTrue);

    final table = _table(bytes);
    expect(table, (offset: _strings + 4, size: pool.length - 4));
    expect(table.offset + table.size, _signature);
    expect(bytes.sublist(table.offset, table.offset + 11), names);
    expect(bytes.sublist(_signature), List.filled(16, 0xEE));
  });

  test('leaves a full pool with no room in place', () {
    final pool = [
      ...names,
      ...List.filled(_signature - _strings - 12, 0x41),
      0,
    ];
    final bytes = _machO(pool: pool);
    final before = Uint8List.fromList(bytes);

    expect(MachOStringTableAlignment.align(bytes, invalid: invalid), isFalse);
    expect(bytes, before);
    expect(
      MachOStringTableAlignment.isMisaligned(bytes, invalid: invalid),
      isTrue,
    );
  });

  test('ignores aligned pools and non-Mach-O files', () {
    final bytes = _machO(pool: names, strings: _strings + 4);
    final before = Uint8List.fromList(bytes);
    expect(MachOStringTableAlignment.align(bytes, invalid: invalid), isFalse);
    expect(bytes, before);
    expect(
      MachOStringTableAlignment.align(
        Uint8List.fromList([0xCA, 0xFE, 0xBA, 0xBE]),
        invalid: invalid,
      ),
      isFalse,
    );
  });

  test('rejects a string pool outside the file', () {
    final bytes = _machO(pool: names);
    ByteData.sublistView(
      bytes,
    ).setUint32(32 + 72 + 16, 0x7FFFFFF0, Endian.little);
    expect(
      () => MachOStringTableAlignment.align(bytes, invalid: invalid),
      throwsStateError,
    );
  });
}
