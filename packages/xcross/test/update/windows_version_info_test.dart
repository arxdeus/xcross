// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:test/test.dart';

import '../../tool/windows_version_info.dart';

const _pe = 0x80;
const _optional = _pe + 24;
const _sections = _optional + 240;
const _manifest = 'manifest';
const _snapshot = 'AOT snapshot';

/// A PE32+ image with a manifest in `.rsrc` and a Dart `snapshot` section
/// behind it, the layout `dart build cli` produces.
Uint8List _image({int snapshotAddress = 0x2000}) {
  final bytes = Uint8List(0x600);
  final data = ByteData.sublistView(bytes);
  void u16(int offset, int value) =>
      data.setUint16(offset, value, Endian.little);
  void u32(int offset, int value) =>
      data.setUint32(offset, value, Endian.little);
  u32(0x3C, _pe);
  u32(_pe, 0x00004550);
  u16(_pe + 6, 2);
  u16(_pe + 20, 240);
  u16(_optional, 0x20B);
  u32(_optional + 32, 0x1000);
  u32(_optional + 36, 0x200);
  u32(_optional + 112 + 16, 0x1000);
  u32(_optional + 112 + 20, 0x60);
  void section(int index, int size, int address, int raw) {
    final header = _sections + index * 40;
    u32(header + 8, size);
    u32(header + 12, address);
    u32(header + 16, 0x200);
    u32(header + 20, raw);
  }

  section(0, 0x60, 0x1000, 0x200);
  section(1, _snapshot.length, snapshotAddress, 0x400);
  for (final (directory, id, target) in [
    (0, 24, 0x80000018),
    (0x18, 1, 0x80000030),
    (0x30, 1033, 0x48),
  ]) {
    u16(0x200 + directory + 14, 1);
    u32(0x200 + directory + 16, id);
    u32(0x200 + directory + 20, target);
  }
  u32(0x248, 0x1058);
  u32(0x24C, _manifest.length);
  bytes
    ..setAll(0x258, _manifest.codeUnits)
    ..setAll(0x400, _snapshot.codeUnits);
  return bytes;
}

Uint8List _stamp(Uint8List image, {String version = '2.4.3'}) =>
    stampWindowsVersionInfo(
      image,
      fileName: 'xcross.exe',
      description: 'fixture',
      version: version,
    );

String _utf16(Uint8List bytes) => String.fromCharCodes([
  for (var i = 0; i + 1 < bytes.length; i += 2) bytes[i] | bytes[i + 1] << 8,
]);

void main() {
  test('adds product metadata and keeps the snapshot reachable', () {
    final stamped = _stamp(_image());
    final data = ByteData.sublistView(stamped);
    int u32(int offset) => data.getUint32(offset, Endian.little);

    final snapshot = u32(_sections + 40 + 20);
    expect(snapshot % 0x200, 0);
    expect(
      String.fromCharCodes(stamped, snapshot, snapshot + _snapshot.length),
      _snapshot,
    );
    expect(u32(_sections + 40 + 12), 0x2000, reason: 'addresses stay');

    // Types are sorted: version (16) before manifest (24).
    expect([u32(0x210), u32(0x218)], [16, 24]);
    final resources = Uint8List.sublistView(stamped, 0x200, snapshot);
    expect(String.fromCharCodes(resources), contains(_manifest));
    final text = _utf16(resources);
    for (final expected in [
      'ProductName\u0000xcross\u0000',
      'ProductVersion\u0000\u00002.4.3\u0000',
      'OriginalFilename\u0000\u0000xcross.exe\u0000',
    ]) {
      expect(
        text.replaceAll('\u0000', ' ').replaceAll(RegExp(' +'), ' '),
        contains(expected.replaceAll(RegExp('\u0000+'), ' ')),
      );
    }
  });

  test('replaces existing version info instead of adding a second one', () {
    final twice = _stamp(_stamp(_image(), version: '1.0.0'));
    expect(twice, _stamp(_image()));
  });

  test('accepts a version that is not a release', () {
    expect(() => _stamp(_image(), version: 'unreleased'), returnsNormally);
  });

  test('refuses images it cannot rewrite safely', () {
    expect(
      () => _stamp(_image(snapshotAddress: 0x1100)),
      throwsFormatException,
    );
    final signed = _image();
    ByteData.sublistView(
      signed,
    ).setUint32(_optional + 112 + 32, 0x600, Endian.little);
    expect(() => _stamp(signed), throwsFormatException);
  });
}
