// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';

@internal
abstract final class AotSymbolTable {
  static const _signature = 0x1d;
  static const _le = Endian.little;

  /// Convert llvm-strip's two-byte sentinel to the four zero bytes used by
  /// Apple strip. Only consume space from the signature about to be replaced.
  static Uint8List prepare(Uint8List bytes) {
    try {
      _normalize(bytes);
    } on FormatException {
      // Leave unfamiliar layouts to the signer's normal validation.
    }
    return bytes;
  }

  static void _normalize(Uint8List bytes) {
    final file = MachOFile.parse(
      bytes,
      invalid: (m) => throw FormatException(m),
    );
    if (file.cpuType != MachOConstants.cpuTypeArm64 ||
        file.fileType != MachOConstants.mhDylib) {
      return;
    }
    final sym = file.commands
        .where((c) => c.type == MachOConstants.lcSymtab)
        .singleOrNull;
    final sig = file.commands.where((c) => c.type == _signature).singleOrNull;
    final segment = file.commands
        .where(
          (c) =>
              c.type == MachOConstants.lcSegment64 &&
              c.size >= 72 &&
              file.fixedName(c.offset + 8) == '__LINKEDIT',
        )
        .singleOrNull;
    if (sym == null ||
        sym.size != 24 ||
        sig == null ||
        sig.size != 16 ||
        segment == null) {
      return;
    }
    final data = file.data;
    final table = file.parseSymbolTable(sym);
    final start = table.stringsOffset;
    final end = start + table.stringsSize;
    final limit = data.getUint32(sig.offset + 8, _le);
    final linkedit = data.getUint64(segment.offset + 40, _le);
    if (linkedit < MachOConstants.headerSize64 + data.getUint32(20, _le) ||
        linkedit + data.getUint64(segment.offset + 48, _le) != bytes.length ||
        table.symbolOffset < linkedit ||
        table.symbolCount == 0 ||
        table.symbolOffset + table.symbolCount * 16 != start ||
        table.stringsSize < 4 ||
        bytes[start] != 32 ||
        bytes[start + 1] != 0 ||
        ((end + 15) & ~15) != limit ||
        limit + data.getUint32(sig.offset + 12, _le) != bytes.length) {
      return;
    }
    var used = end;
    while (used > start + 2 && bytes[used - 1] == 0) {
      used--;
    }
    if (used == end || used == start + 2) return;
    for (var entry = table.symbolOffset; entry < start; entry += 16) {
      final index = data.getUint32(entry, _le);
      if (bytes[entry + 4] != 0x0f ||
          index < 2 ||
          start + index >= used ||
          bytes[start + index] == 0) {
        return;
      }
    }
    final size = (used - start + 3 + 7) & ~7;
    final offset = (start + size + 15) & ~15;
    if (offset >= bytes.length || offset < limit || offset > 0xffffffff) return;
    for (var entry = table.symbolOffset; entry < start; entry += 16) {
      data.setUint32(entry, data.getUint32(entry, _le) + 2, _le);
    }
    bytes.setRange(start + 4, used + 2, bytes, start + 2);
    bytes.fillRange(start, start + 4, 0);
    bytes.fillRange(used + 2, bytes.length, 0);
    data
      ..setUint32(sym.offset + 20, size, _le)
      ..setUint32(sig.offset + 8, offset, _le)
      ..setUint32(sig.offset + 12, bytes.length - offset, _le);
  }
}
