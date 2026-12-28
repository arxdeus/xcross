// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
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

  test('removes only the runtime search paths asked for', () {
    const paths = ['/usr/lib/swift', '/home/me/swift/iphoneos', '@loader_path'];
    final bytes = Uint8List(512);
    final data = ByteData.sublistView(bytes);
    data.setUint32(0, 0xfeedfacf, Endian.little);
    data.setUint32(16, paths.length, Endian.little);
    var offset = 32;
    for (final path in paths) {
      data
        ..setUint32(offset, 0x8000001c, Endian.little)
        ..setUint32(offset + 4, 48, Endian.little)
        ..setUint32(offset + 8, 12, Endian.little);
      bytes.setAll(offset + 12, path.codeUnits);
      offset += 48;
    }
    data.setUint32(20, offset - 32, Endian.little);
    final original = Uint8List.fromList(bytes);

    expect(ReleaseSymbolStripper.removeRpaths(bytes, (_) => false), isFalse);
    expect(bytes, original);
    expect(
      ReleaseSymbolStripper.removeRpaths(bytes, (p) => p.startsWith('/home')),
      isTrue,
    );
    expect(data.getUint32(16, Endian.little), 2);
    expect(data.getUint32(20, Endian.little), 96);
    expect(bytes.sublist(32, 80), original.sublist(32, 80));
    expect(bytes.sublist(80, 128), original.sublist(128, 176));
    expect(bytes.sublist(128, 176), everyElement(0));
  });

  test('only the Swift toolchain of this machine is a toolchain path', () {
    bool matches(String rpath, {bool exists = true}) =>
        ReleaseSymbolStripper.isToolchainRpath(rpath, exists: (_) => exists);

    for (final rpath in [
      '/home/me/swift/usr/lib/swift-6.2/iphoneos',
      '/usr/lib/swift-6.2/iphoneos',
      r'C:\Swift\usr\lib\swift-6.2\iphoneos',
      'C:/Swift/usr/lib/swift/iphoneos',
    ]) {
      expect(matches(rpath), isTrue, reason: rpath);
      expect(matches(rpath, exists: false), isFalse, reason: rpath);
    }
    for (final rpath in [
      '',
      'Frameworks',
      '@executable_path/Frameworks',
      '/usr/lib',
      '/usr/lib/swift',
      '/usr/local/lib',
      '/Library/Frameworks',
      '/System/Library/Frameworks',
      '/Applications/Xcode.app/Contents/Developer/usr/lib/swift-6.2/iphoneos',
    ]) {
      expect(matches(rpath), isFalse, reason: rpath);
    }
  });

  test('repairs the Swift runtime path written with Windows separators', () {
    final bytes = Uint8List(128);
    final data = ByteData.sublistView(bytes)
      ..setUint32(0, 0xfeedfacf, Endian.little)
      ..setUint32(16, 1, Endian.little)
      ..setUint32(20, 32, Endian.little)
      ..setUint32(32, 0x8000001c, Endian.little)
      ..setUint32(36, 32, Endian.little)
      ..setUint32(40, 12, Endian.little);
    bytes.setAll(44, r'\usr\lib\swift'.codeUnits);

    expect(NativeTargetCompiler.repairWindowsSwiftRpath(bytes), isTrue);
    expect(String.fromCharCodes(bytes, 44, 58), '/usr/lib/swift');
    expect(data.getUint32(20, Endian.little), 32);
    expect(NativeTargetCompiler.repairWindowsSwiftRpath(bytes), isFalse);
  });
}
