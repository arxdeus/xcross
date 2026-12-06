import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';

/// Re-aligns the `LC_SYMTAB` string pool of a thin 64-bit Mach-O.
///
/// `llvm-objcopy` before LLVM 23, which Rust ships as `rust-objcopy` and runs
/// for `strip = "debuginfo"` (the release profile default), lays the string
/// pool out right after the 4-byte indirect symbol entries. An odd number of
/// those entries leaves the pool 4-byte aligned. dyld on iOS 26 and earlier
/// loads such a library, while iOS 27 refuses it with "mis-aligned LINKEDIT
/// string pool", so `dlopen` of a Rust native asset fails at launch.
///
/// The pool moves forward to the next pointer-aligned offset when the gap
/// before the following `__LINKEDIT` blob (usually the code signature, which
/// is 16-byte aligned) or the pool's own trailing NUL padding has room for
/// it. Symbols index the pool relative to its start, so moving it as a whole
/// keeps them valid. The ad-hoc page hashes change with it and are refreshed
/// by `MachOCodeSignature.refreshAdHocPageHashes` afterwards.
typedef _Table = ({
  MachOFile file,
  MachOLoadCommand command,
  int offset,
  int size,
});

@internal
abstract final class MachOStringTableAlignment {
  static const _pointerSize = 8;
  static const _lcDysymtab = 0xB;
  static const _lcDyldInfo = 0x22;
  static const _lcDyldInfoOnly = 0x8000_0022;

  /// `linkedit_data_command`s: code signature, split info, function starts,
  /// data in code, code signing DRs, linker optimization hints, exports trie,
  /// chained fixups, atom info and function variants.
  static const _linkeditDataCommands = {
    0x1D,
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

  /// Whether the string pool of [bytes] is misaligned.
  static bool isMisaligned(Uint8List bytes, {required InvalidMachO invalid}) {
    final table = _stringTable(bytes, invalid);
    return table != null && table.offset % _pointerSize != 0;
  }

  /// Aligns the string pool of [bytes] in place. Returns `true` when it was
  /// moved, `false` when it was already aligned, there is none, or there is no
  /// room to move it without relinking.
  static bool align(Uint8List bytes, {required InvalidMachO invalid}) {
    final table = _stringTable(bytes, invalid);
    if (table == null || table.offset % _pointerSize == 0) return false;
    final file = table.file;
    final start = table.offset;
    final size = table.size;
    final target = (start + _pointerSize - 1) & ~(_pointerSize - 1);
    final shift = target - start;
    final limit = _nextBlobStart(file, start, size);
    int newSize;
    if (start + size + shift <= limit) {
      newSize = size;
    } else if (size > shift &&
        _isZero(bytes, start + size - shift - 1, shift + 1)) {
      // Drop trailing padding, keeping the last string's terminator.
      newSize = size - shift;
    } else {
      return false;
    }
    final pool = Uint8List.fromList(
      Uint8List.sublistView(bytes, start, start + newSize),
    );
    bytes.fillRange(start, start + size, 0);
    bytes.setRange(target, target + newSize, pool);
    file.data
      ..setUint32(table.command.offset + 16, target, Endian.little)
      ..setUint32(table.command.offset + 20, newSize, Endian.little);
    return true;
  }

  static _Table? _stringTable(Uint8List bytes, InvalidMachO invalid) {
    if (bytes.length < MachOConstants.headerSize64 ||
        ByteData.sublistView(bytes).getUint32(0, Endian.little) !=
            MachOConstants.magic64) {
      return null;
    }
    final file = MachOFile.parse(bytes, invalid: invalid);
    for (final command in file.commands) {
      if (command.type != MachOConstants.lcSymtab) continue;
      if (command.size < 24) invalid('LC_SYMTAB is shorter than 24 bytes');
      final offset = file.data.getUint32(command.offset + 16, Endian.little);
      final size = file.data.getUint32(command.offset + 20, Endian.little);
      if (size == 0) return null;
      if (!MachOFile.rangeFits(offset, size, bytes.length)) {
        invalid('string table exceeds file bounds');
      }
      return (file: file, command: command, offset: offset, size: size);
    }
    return null;
  }

  /// The first `__LINKEDIT` byte after the pool that something else owns:
  /// the start of another blob, the end of `__LINKEDIT`, or the end of file.
  static int _nextBlobStart(MachOFile file, int start, int size) {
    final data = file.data;
    var limit = file.bytes.length;
    void consider(int offset, int length) {
      if (length > 0 && offset >= start + size && offset < limit) {
        limit = offset;
      }
    }

    int u32(int offset) => data.getUint32(offset, Endian.little);
    for (final command in file.commands) {
      final at = command.offset;
      switch (command.type) {
        case MachOConstants.lcSegment64 when command.size >= 72:
          final fileOffset = data.getUint64(at + 40, Endian.little);
          final fileSize = data.getUint64(at + 48, Endian.little);
          final end = fileOffset + fileSize;
          if (fileOffset <= start && start < end && end < limit) limit = end;
          if (fileOffset >= start + size) consider(fileOffset, fileSize);
        case MachOConstants.lcSymtab when command.size >= 24:
          consider(u32(at + 8), u32(at + 12) * 16);
        case _lcDysymtab when command.size >= 80:
          consider(u32(at + 32), u32(at + 36));
          consider(u32(at + 40), u32(at + 44));
          consider(u32(at + 48), u32(at + 52));
          consider(u32(at + 56), u32(at + 60));
          consider(u32(at + 64), u32(at + 68));
          consider(u32(at + 72), u32(at + 76));
        case _lcDyldInfo || _lcDyldInfoOnly when command.size >= 48:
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

  static bool _isZero(Uint8List bytes, int start, int length) {
    for (var index = start; index < start + length; index++) {
      if (bytes[index] != 0) return false;
    }
    return true;
  }
}
