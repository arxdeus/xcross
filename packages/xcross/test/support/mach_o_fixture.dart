// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

const armCpuType = 0x0100000c;
const x86CpuType = 0x01000007;

/// A 64-bit Mach-O header, with an `LC_BUILD_VERSION` when [platform] is set.
Uint8List machO({int cpuType = armCpuType, int? platform}) {
  final data = ByteData(platform == null ? 32 : 56)
    ..setUint32(0, 0xfeedfacf, Endian.little)
    ..setUint32(4, cpuType, Endian.little)
    ..setUint32(12, 1, Endian.little);
  if (platform != null) {
    data
      ..setUint32(16, 1, Endian.little)
      ..setUint32(20, 24, Endian.little)
      ..setUint32(32, 0x32, Endian.little)
      ..setUint32(36, 24, Endian.little)
      ..setUint32(40, platform, Endian.little);
  }
  return data.buffer.asUint8List();
}

/// A universal binary holding [slices] as (CPU type, contents).
Uint8List universal(List<(int, Uint8List)> slices) {
  final headerSize = 8 + slices.length * 20;
  final header = ByteData(headerSize)
    ..setUint32(0, 0xcafebabe)
    ..setUint32(4, slices.length);
  var offset = headerSize;
  for (final (index, (cpuType, contents)) in slices.indexed) {
    final base = 8 + index * 20;
    header
      ..setUint32(base, cpuType)
      ..setUint32(base + 8, offset)
      ..setUint32(base + 12, contents.length);
    offset += contents.length;
  }
  return Uint8List.fromList([
    ...header.buffer.asUint8List(),
    for (final (_, contents) in slices) ...contents,
  ]);
}

/// A static archive of [members].
Uint8List archive(List<Uint8List> members, {bool longNames = false}) {
  final builder = BytesBuilder()..add(ascii.encode('!<arch>\n'));
  for (final member in members) {
    final longName = longNames
        ? ascii.encode('a_long_name.o\x00\x00\x00')
        : null;
    final size = member.length + (longName?.length ?? 0);
    final name = longName == null ? 'member.o/' : '#1/${longName.length}';
    builder
      ..add(ascii.encode('${name.padRight(48)}${'$size'.padRight(10)}`\n'))
      ..add(longName ?? const [])
      ..add(member);
    if (size.isOdd) builder.addByte(10);
  }
  return builder.takeBytes();
}
