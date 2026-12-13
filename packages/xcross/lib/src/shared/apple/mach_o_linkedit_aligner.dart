// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/errors/errors.dart';

/// Repairs Mach-O symbol tables whose string table is not 8-byte aligned.
///
/// `llvm-objcopy`/`llvm-strip` before LLVM 23 (also shipped by Rust as
/// `rust-objcopy`, which strips release libraries) and older `ld64.lld` pack
/// `LC_SYMTAB.stroff` directly after the indirect symbol table without
/// padding. That table holds 4-byte entries, so an odd symbol count leaves
/// `stroff` 4-byte aligned. Apple's linker always pads to 8, and dyld on iOS
/// 27 (and some iOS 26 builds) enforces it: loading such a library fails with
///
///     mis-aligned LINKEDIT string pool, fileOffset=0x...
///
/// which aborts dynamic loading and app launch.
///
/// [alignBytes] slides the string table forward by the few bytes needed, into
/// the free gap before the next `__LINKEDIT` blob (usually the 16-byte aligned
/// code signature) when there is one, otherwise shortening it by the same
/// amount and consuming the run of NUL padding the linker leaves at the end.
/// Byte `stroff + i` becomes `newStroff + i`, so every `n_strx` index in the
/// symbol table still resolves to its original name and the file keeps its
/// exact length: no offset outside the string table moves, and nothing else
/// has to be rewritten.
///
/// When neither has room, [relocateBytes] moves the string table and the
/// code signature behind it into a grown copy, which the caller must then
/// re-sign ad hoc. Page hashes of an in-place repair are refreshed by
/// `AdHocSignatureRefresher`, or the signature is replaced by a later signer.
@internal
abstract final class MachOLinkeditAligner {
  /// `LC_DYSYMTAB` — locates the indirect symbol table.
  static const _dysymtab = 0x0b;

  /// Apple's alignment for the LINKEDIT string pool.
  static const _stringTableAlignment = 8;

  static const _codeSignature = 0x1D;
  static const _dyldInfo = 0x22;
  static const _dyldInfoOnly = 0x8000_0022;
  static const _pageSize = 0x4000;

  /// `linkedit_data_command`s: code signature, split info, function starts,
  /// data in code, code signing DRs, linker optimization hints, atom info,
  /// function variants, exports trie and chained fixups.
  static const _linkeditDataCommands = {
    _codeSignature,
    0x1E,
    0x26,
    0x29,
    0x2B,
    0x2E,
    0x36,
    0x37,
    0x8000_0033,
    0x8000_0034,
  };

  /// Aligns the string table inside [bytes] in place.
  ///
  /// Returns true when [bytes] were modified.
  static bool alignBytes(
    Uint8List bytes, {
    required String source,
    InvalidMachO? invalid,
  }) {
    if (!_isMachO64(bytes)) return false;
    final file = MachOFile.parse(
      bytes,
      invalid: (message) => _invalid(source, message, invalid),
    );

    MachOLoadCommand? symtab;
    for (final command in file.commands) {
      if (command.type == MachOConstants.lcSymtab) symtab = command;
    }
    if (symtab == null) return false;
    if (symtab.size < 24) {
      file.invalid('LC_SYMTAB is shorter than 24 bytes');
    }

    final stringsOffset = file.data.getUint32(
      symtab.offset + 16,
      Endian.little,
    );
    final stringsSize = file.data.getUint32(symtab.offset + 20, Endian.little);
    final padding =
        (_stringTableAlignment - (stringsOffset % _stringTableAlignment)) %
        _stringTableAlignment;
    if (padding == 0) return false;
    if (!MachOFile.rangeFits(stringsOffset, stringsSize, bytes.length)) {
      file.invalid('LC_SYMTAB string table exceeds file bounds');
    }
    if (stringsSize <= padding) return false;

    // Free bytes between the table and whatever follows it take the shift
    // without dropping anything.
    if (stringsOffset + stringsSize + padding <=
        _nextBlobStart(file, stringsOffset, stringsSize)) {
      bytes.setRange(
        stringsOffset + padding,
        stringsOffset + padding + stringsSize,
        bytes.sublist(stringsOffset, stringsOffset + stringsSize),
      );
      bytes.fillRange(stringsOffset, stringsOffset + padding, 0);
      file.data.setUint32(
        symtab.offset + 16,
        stringsOffset + padding,
        Endian.little,
      );
      return true;
    }

    // The shift is only lossless if the bytes it drops are the linker's own
    // NUL padding. Anything else would be a name a symbol still points at.
    final tailStart = stringsOffset + stringsSize - padding;
    for (
      var offset = tailStart;
      offset < stringsOffset + stringsSize;
      offset++
    ) {
      if (bytes[offset] != 0) return false;
    }
    // At least one terminator must remain inside the shortened table. With
    // only three padding bytes, the fourth removed NUL ends the final name.
    if (bytes[tailStart - 1] != 0) return false;

    // Nothing may live between the indirect symbol table and the strings, or
    // sliding the strings forward would overwrite it.
    if (!_indirectTableEndsAt(file, stringsOffset)) return false;

    bytes.setRange(
      stringsOffset + padding,
      stringsOffset + stringsSize,
      bytes.sublist(stringsOffset, tailStart),
    );
    bytes.fillRange(stringsOffset, stringsOffset + padding, 0);

    file.data.setUint32(
      symtab.offset + 16,
      stringsOffset + padding,
      Endian.little,
    );
    file.data.setUint32(
      symtab.offset + 20,
      stringsSize - padding,
      Endian.little,
    );
    return true;
  }

  /// Whether the `LC_SYMTAB` string table of [bytes] is not 8-byte aligned.
  static bool isMisaligned(
    Uint8List bytes, {
    required String source,
    InvalidMachO? invalid,
  }) {
    final table = _stringTable(bytes, source, invalid);
    return table != null && table.offset % _stringTableAlignment != 0;
  }

  /// A copy of [bytes] with the string table moved to an 8-byte boundary and
  /// the code signature, if any, moved behind it and emptied, for when
  /// [alignBytes] finds no room. The copy must be re-signed. Returns null
  /// when the table is aligned or anything but the signature follows it.
  static Uint8List? relocateBytes(
    Uint8List bytes, {
    required String source,
    InvalidMachO? invalid,
  }) {
    final table = _stringTable(bytes, source, invalid);
    if (table == null || table.offset % _stringTableAlignment == 0) {
      return null;
    }
    final file = table.file;
    final start = table.offset;
    final end = start + table.size;
    MachOLoadCommand? signature;
    MachOLoadCommand? linkedit;
    for (final command in file.commands) {
      if (command.type == _codeSignature && command.size >= 16) {
        signature = command;
      }
      if (command.type == MachOConstants.lcSegment64 &&
          command.size >= 72 &&
          file.fixedName(command.offset + 8) == '__LINKEDIT') {
        linkedit = command;
      }
    }
    if (linkedit == null) return null;
    final data = file.data;
    final linkeditOffset = data.getUint64(linkedit.offset + 40, Endian.little);
    final linkeditEnd =
        linkeditOffset + data.getUint64(linkedit.offset + 48, Endian.little);
    final signatureOffset = signature == null
        ? null
        : data.getUint32(signature.offset + 8, Endian.little);
    // Only the signature, which the caller replaces, may follow the table.
    final next = _nextBlobStart(file, start, table.size);
    if (next != (signatureOffset ?? linkeditEnd) || linkeditEnd < end) {
      return null;
    }
    final target = _alignUp(start, _stringTableAlignment);
    final tableEnd = target + table.size;
    final length = signature == null ? tableEnd : _alignUp(tableEnd, 16);
    final output = Uint8List(length)
      ..setRange(0, start, bytes)
      ..setRange(target, tableEnd, bytes, start);
    final out = ByteData.sublistView(output)
      ..setUint32(table.command.offset + 16, target, Endian.little);
    if (signature != null) {
      out
        ..setUint32(signature.offset + 8, length, Endian.little)
        ..setUint32(signature.offset + 12, 0, Endian.little);
    }
    final fileSize = length - linkeditOffset;
    final vmSize = data.getUint64(linkedit.offset + 32, Endian.little);
    out
      ..setUint64(linkedit.offset + 48, fileSize, Endian.little)
      ..setUint64(
        linkedit.offset + 32,
        vmSize >= fileSize ? vmSize : _alignUp(fileSize, _pageSize),
        Endian.little,
      );
    return output;
  }

  static ({MachOFile file, MachOLoadCommand command, int offset, int size})?
  _stringTable(Uint8List bytes, String source, InvalidMachO? invalid) {
    if (!_isMachO64(bytes)) return null;
    final file = MachOFile.parse(
      bytes,
      invalid: (message) => _invalid(source, message, invalid),
    );
    for (final command in file.commands) {
      if (command.type != MachOConstants.lcSymtab) continue;
      if (command.size < 24) file.invalid('LC_SYMTAB is shorter than 24 bytes');
      final offset = file.data.getUint32(command.offset + 16, Endian.little);
      final size = file.data.getUint32(command.offset + 20, Endian.little);
      if (size == 0) return null;
      if (!MachOFile.rangeFits(offset, size, bytes.length)) {
        file.invalid('LC_SYMTAB string table exceeds file bounds');
      }
      return (file: file, command: command, offset: offset, size: size);
    }
    return null;
  }

  /// The first byte after the string table that something else owns: another
  /// `__LINKEDIT` blob, the end of `__LINKEDIT`, or the end of the file.
  static int _nextBlobStart(MachOFile file, int start, int size) {
    final data = file.data;
    final end = start + size;
    var limit = file.bytes.length;
    void consider(int offset, int length) {
      if (length > 0 && offset >= end && offset < limit) limit = offset;
    }

    int u32(int offset) => data.getUint32(offset, Endian.little);
    for (final command in file.commands) {
      final at = command.offset;
      switch (command.type) {
        case MachOConstants.lcSegment64 when command.size >= 72:
          final fileOffset = data.getUint64(at + 40, Endian.little);
          final segmentEnd =
              fileOffset + data.getUint64(at + 48, Endian.little);
          if (fileOffset <= start && start < segmentEnd) {
            consider(segmentEnd, 1);
          }
          consider(fileOffset, segmentEnd - fileOffset);
        case MachOConstants.lcSymtab when command.size >= 24:
          consider(u32(at + 8), u32(at + 12) * 16);
        case _dysymtab when command.size >= 80:
          for (var field = 32; field < 80; field += 8) {
            consider(u32(at + field), u32(at + field + 4));
          }
        case _dyldInfo || _dyldInfoOnly when command.size >= 48:
          for (var field = 8; field < 48; field += 8) {
            consider(u32(at + field), u32(at + field + 4));
          }
        case final type
            when _linkeditDataCommands.contains(type) && command.size >= 16:
          consider(u32(at + 8), u32(at + 12));
      }
    }
    return limit;
  }

  static int _alignUp(int value, int alignment) =>
      (value + alignment - 1) ~/ alignment * alignment;

  /// Whether the indirect symbol table ends exactly where the strings begin.
  ///
  /// This is the layout that produces the misalignment, and the only one where
  /// the gap being claimed is known to belong to nobody. A file without
  /// `LC_DYSYMTAB` has no indirect table to collide with.
  static bool _indirectTableEndsAt(MachOFile file, int stringsOffset) {
    for (final command in file.commands) {
      if (command.type != _dysymtab) continue;
      if (command.size < 80) {
        file.invalid('LC_DYSYMTAB is shorter than 80 bytes');
      }
      final indirectOffset = file.data.getUint32(
        command.offset + 56,
        Endian.little,
      );
      final indirectCount = file.data.getUint32(
        command.offset + 60,
        Endian.little,
      );
      if (indirectOffset == 0 || indirectCount == 0) return true;
      return indirectOffset + indirectCount * 4 == stringsOffset;
    }
    return true;
  }

  static bool _isMachO64(Uint8List bytes) {
    if (bytes.length < MachOConstants.headerSize64) return false;
    return ByteData.sublistView(bytes).getUint32(0, Endian.little) ==
        MachOConstants.magic64;
  }

  static Never _invalid(String source, String message, InvalidMachO? invalid) {
    final full = '$source: invalid Mach-O: $message';
    if (invalid != null) invalid(full);
    throw XcrossError(full);
  }
}
