// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'package:xcross/src/shared/apple/mach_o.dart';

const _sourceVersion = 0x2a;
const _commandSize = 16;

@internal
bool emitDefaultSourceVersion(Uint8List bytes) {
  final MachOFile file;
  final int insertion;
  try {
    file = MachOFile.parse(
      bytes,
      invalid: (message) => throw FormatException(message),
    );
    final offset = _insertionOffset(file);
    if (offset == null) return false;
    insertion = offset;
  } on FormatException {
    return false;
  }
  final data = file.data;
  final size = data.getUint32(20, Endian.little);
  final end = MachOConstants.headerSize64 + size;
  if (end + _commandSize > bytes.length ||
      data.getUint64(end, Endian.little) != 0 ||
      data.getUint64(end + 8, Endian.little) != 0) {
    return false;
  }
  final commands = _orderedCommands(file);
  final header = BytesBuilder(copy: false);
  for (final command in commands) {
    header.add(
      Uint8List.sublistView(
        bytes,
        command.offset,
        command.offset + command.size,
      ),
    );
    if (command.offset + command.size == insertion) {
      final version = Uint8List(_commandSize)
        ..[0] = _sourceVersion
        ..[4] = _commandSize;
      header.add(version);
    }
  }
  bytes.setAll(MachOConstants.headerSize64, header.takeBytes());
  data
    ..setUint32(16, file.commands.length + 1, Endian.little)
    ..setUint32(20, size + _commandSize, Endian.little);
  return true;
}

List<MachOLoadCommand> _orderedCommands(MachOFile file) {
  const id = 0xd;
  const encryption = 0x2c;
  const rpath = 0x8000001c;
  const loads = {0xc, 0x80000018, 0x8000001f, 0x80000023, 0x20};
  final original = file.commands;
  final dependencies = original.where((c) => loads.contains(c.type));
  if (dependencies.isEmpty) return original;
  final metadata = original
      .where((c) => c.type == id || c.type == encryption || c.type == rpath)
      .toList();
  final segmentsEnd = original.lastWhere(
    (c) => c.type == MachOConstants.lcSegment64,
  );
  final first = dependencies.first;
  final last = dependencies.last;
  return [
    for (final command in original) ...[
      if (command == first) ...metadata.where((c) => c.type == encryption),
      if (!metadata.contains(command)) command,
      if (command == segmentsEnd) ...metadata.where((c) => c.type == id),
      if (command == last) ...metadata.where((c) => c.type == rpath),
    ],
  ];
}

int? _insertionOffset(MachOFile file) {
  const mhExecute = 2;
  const codeSignature = 0x1d;
  const buildVersion = 0x32;
  const ios = 2;
  if (file.cpuType != MachOConstants.cpuTypeArm64 ||
      (file.fileType != mhExecute && file.fileType != MachOConstants.mhDylib)) {
    return null;
  }
  final data = file.data;
  final requiredEnd =
      MachOConstants.headerSize64 +
      data.getUint32(20, Endian.little) +
      _commandSize;
  int? insertion;
  var foundText = false;
  for (final command in file.commands) {
    final offset = command.offset;
    if (command.size % 8 != 0) return null;
    switch (command.type) {
      case codeSignature || _sourceVersion:
        return null;
      case buildVersion:
        if (insertion != null ||
            command.size < 24 ||
            data.getUint32(offset + 8, Endian.little) != ios ||
            command.size !=
                24 + 8 * data.getUint32(offset + 20, Endian.little)) {
          return null;
        }
        insertion = offset + command.size;
      case MachOConstants.lcSegment64:
        final sections = file.parseSections([command]);
        if (command.size != 72 + 80 * sections.length) return null;
        final name = file.fixedName(offset + 8);
        final start = data.getUint64(offset + 40, Endian.little);
        final size = data.getUint64(offset + 48, Endian.little);
        if (name == '__TEXT') {
          if (foundText ||
              start != 0 ||
              size < requiredEnd ||
              sections.isEmpty ||
              sections.any(
                (s) =>
                    s.segment != name ||
                    s.fileOffset < requiredEnd ||
                    s.fileOffset >= size,
              )) {
            return null;
          }
          foundText = true;
        } else if (size != 0 && start < requiredEnd) {
          return null;
        }
      case MachOConstants.lcSymtab:
        final table = file.parseSymbolTable(command);
        if ((table.symbolCount != 0 && table.symbolOffset < requiredEnd) ||
            (table.stringsSize != 0 && table.stringsOffset < requiredEnd)) {
          return null;
        }
    }
  }
  return foundText ? insertion : null;
}
