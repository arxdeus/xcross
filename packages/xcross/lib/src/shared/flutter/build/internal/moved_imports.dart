part of 'native_asset_linkage.dart';

@internal
int restoreMovedWeakImports(
  Uint8List bytes, {
  required String? Function(String installName) readStub,
}) {
  try {
    final file = MachOFile.parse(
      bytes,
      invalid: (error) => throw FormatException(error),
    );
    if (file.fileType != 2 ||
        file.cpuType != MachOConstants.cpuTypeArm64 ||
        file.data.getUint32(_headerFlagsOffset, Endian.little) &
                (_twoLevelNamespace | _forceFlatNamespace) !=
            _twoLevelNamespace) {
      return 0;
    }
    return MovedImports(file).restore(readStub);
  } on FormatException {
    return 0;
  }
}

@internal
final class MovedImports {
  MovedImports(this.file);
  final MachOFile file;
  final libraries = <String>[''];
  final weak = <int>{};
  final boundWeak = <int>{};
  final boundStrong = <int>{};
  final bindings = <String, Set<int>>{};
  final providers = <String, int>{};
  final excluded = <String>{};
  int word(int offset) => file.data.getUint32(offset, Endian.little);

  int restore(String? Function(String installName) readStub) {
    int? info;
    int? minimum;
    int? linkStart;
    int? linkEnd;
    MachOSymbolTable? table;
    for (final cmd in file.commands) {
      final offset = cmd.offset;
      switch (cmd.type) {
        case _chainedFixups || 0x1d:
          return 0;
        case 0x32:
          if (minimum != null || cmd.size < 24 || word(offset + 8) != 2) {
            return 0;
          }
          minimum = word(offset + 12);
        case MachOConstants.lcSegment64:
          if (cmd.size < 72) return 0;
          if (file.fixedName(offset + 8) != '__LINKEDIT') continue;
          if (linkStart != null) return 0;
          linkStart = file.data.getUint64(offset + 40, Endian.little);
          final length = file.data.getUint64(offset + 48, Endian.little);
          if (linkStart < MachOConstants.headerSize64 + word(20) ||
              !MachOFile.rangeFits(linkStart, length, file.bytes.length)) {
            return 0;
          }
          linkEnd = linkStart + length;
        case MachOConstants.lcSymtab:
          if (table != null) return 0;
          table = file.parseSymbolTable(cmd);
        case _dyldInfoOnly || _dyldInfo:
          if (info != null || cmd.size != _dyldInfoMinimumSize) return 0;
          info = offset;
        case 0x0c || 0x80000018 || 0x8000001f || 0x80000023 || 0x20:
          if (cmd.size < 24) return 0;
          final start = word(offset + 8);
          if (start < 24 || start >= cmd.size) return 0;
          final path = file.nullTerminatedString(
            offset + start,
            offset + cmd.size,
            'unterminated library name',
          );
          if (path.isEmpty || libraries.contains(path)) return 0;
          if (cmd.type == 0x80000018) weak.add(libraries.length);
          libraries.add(path);
      }
    }
    if (info == null ||
        minimum == null ||
        linkStart == null ||
        linkEnd == null ||
        table == null ||
        weak.isEmpty ||
        libraries.length > _dynamicLookupOrdinal) {
      return 0;
    }
    if (table.symbolOffset < linkStart ||
        table.symbolOffset + table.symbolCount * _nlistSize >
            table.stringsOffset ||
        table.stringsOffset + table.stringsSize > linkEnd) {
      return 0;
    }
    var next = linkStart;
    for (final field in [8, 16, 24, 32, 40]) {
      final start = word(info + field);
      final length = word(info + field + 4);
      if (length == 0) continue;
      if (start < next ||
          !MachOFile.rangeFits(start, length, table.symbolOffset)) {
        return 0;
      }
      next = start + length;
      if (field == 8 || field == 40) continue;
      final names = <String>{};
      DyldBindStream(Uint8List.sublistView(file.bytes, start, next)).read(
        names,
        lazy: field == 32,
        weak: field == 24,
        onBind: (name, ordinal, opcode) {
          if (ordinal >= libraries.length) throw const FormatException();
          final pos = start + opcode;
          if (ordinal == 0 || field == 24 || file.bytes[pos] == 0x48) {
            excluded.add(name);
          } else if (file.bytes[pos] == 0x41) {
            boundWeak.add(ordinal);
            excluded.add(name);
          } else {
            boundStrong.add(ordinal);
            if (providers.putIfAbsent(name, () => ordinal) != ordinal) {
              excluded.add(name);
            }
            (bindings[name] ??= <int>{}).add(pos);
          }
        },
      );
      if (field != 16) excluded.addAll(names);
    }
    final moved = <String, int>{};
    final swiftLibrary = RegExp(r'^/usr/lib/swift/libswift[\w]+\.dylib$');
    for (final ordinal
        in weak.intersection(boundWeak).difference(boundStrong)) {
      final name = libraries[ordinal];
      if (!swiftLibrary.hasMatch(name)) continue;
      final text = readStub(name);
      if (text == null || !text.contains(r'$ld$previous$')) continue;
      final prior = previousInstallNames(
        text,
        installName: name,
        minimumOs: minimum,
      );
      for (final entry in prior.entries) {
        if (!bindings.containsKey(entry.key)) continue;
        final old = libraries.indexOf(entry.value);
        if (old <= 0 ||
            providers[entry.key] != old ||
            weak.contains(old) ||
            moved.containsKey(entry.key)) {
          excluded.add(entry.key);
          continue;
        }
        moved[entry.key] = old;
      }
    }
    if (moved.isEmpty) return 0;
    final updates = <String, int>{};
    for (var i = 0; i < table.symbolCount; i++) {
      final symbol = table.symbolAt(i);
      if (!_isUndefinedPublicSymbol(symbol.type)) continue;
      final name = table.symbolName(i, symbol);
      final expected = moved[name];
      if (expected == null || excluded.contains(name)) continue;
      final offset =
          table.symbolOffset + i * _nlistSize + _nlistDescriptionOffset;
      final description = file.data.getUint16(offset, Endian.little);
      if (description >> _libraryOrdinalShift != expected ||
          description & _weakReference != 0 ||
          updates.containsKey(name)) {
        return 0;
      }
      updates[name] = offset;
    }
    for (final entry in updates.entries) {
      file.bytes[entry.value] |= _weakReference;
      for (final position in bindings[entry.key]!) {
        file.bytes[position] |= 1;
      }
    }
    return updates.length;
  }
}
