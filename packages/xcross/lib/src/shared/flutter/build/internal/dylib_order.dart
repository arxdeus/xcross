part of 'native_asset_linkage.dart';

@internal
bool reorderClassicDylibs(Uint8List bytes, List<String> order) =>
    _reorder(bytes, (_, _) => order);

bool _reorder(Uint8List bytes, List<String> Function(List<String>, int) plan) {
  try {
    final file = MachOFile.parse(
      bytes,
      invalid: (message) => throw FormatException(message),
    );
    if (file.cpuType != MachOConstants.cpuTypeArm64 ||
        (file.fileType != 2 && file.fileType != MachOConstants.mhDylib) ||
        file.data.getUint32(_headerFlagsOffset, Endian.little) &
                (_twoLevelNamespace | _forceFlatNamespace) !=
            _twoLevelNamespace) {
      return false;
    }
    return ClassicDylibOrder(file).apply(plan);
  } on FormatException {
    return false;
  }
}

@internal
final class ClassicDylibOrder {
  ClassicDylibOrder(this.file);
  final MachOFile file;
  final libraries = <String, MachOLoadCommand>{};
  final edits = <int, int>{};
  int word(int offset) => file.data.getUint32(offset, Endian.little);

  bool apply(List<String> Function(List<String>, int) plan) {
    int? info;
    int? start;
    var device = false;
    MachOSymbolTable? table;
    for (final cmd in file.commands) {
      final at = cmd.offset;
      switch (cmd.type) {
        case _chainedFixups ||
            _exportsTrie ||
            0x1d ||
            0x8000001f ||
            0x80000023 ||
            0x20 ||
            0x16 ||
            0x10:
          return false;
        case 0x32:
          if (device || cmd.size < 24 || word(at + 8) != 2) return false;
          device = true;
        case MachOConstants.lcSegment64:
          if (cmd.size < 72) return false;
          if (file.fixedName(at + 8) != '__LINKEDIT') continue;
          if (start != null) return false;
          start = file.data.getUint64(at + 40, Endian.little);
          final length = file.data.getUint64(at + 48, Endian.little);
          if (start < MachOConstants.headerSize64 + word(20) ||
              start > file.bytes.length ||
              length != file.bytes.length - start) {
            return false;
          }
        case MachOConstants.lcSymtab:
          if (table != null) return false;
          table = file.parseSymbolTable(cmd);
        case _dyldInfoOnly || _dyldInfo:
          if (info != null || cmd.size != _dyldInfoMinimumSize) return false;
          info = at;
        case 0x0c || 0x80000018:
          if (cmd.size < 24 ||
              (libraries.isNotEmpty &&
                  cmd.index != libraries.values.last.index + 1)) {
            return false;
          }
          final offset = word(at + 8);
          if (offset < 24 || offset >= cmd.size) return false;
          final name = file.nullTerminatedString(
            at + offset,
            at + cmd.size,
            'unterminated library',
          );
          if (name.isEmpty || libraries.containsKey(name)) return false;
          libraries[name] = cmd;
      }
    }
    if (!device ||
        info == null ||
        start == null ||
        table == null ||
        libraries.length < 2 ||
        libraries.length >= _dynamicLookupOrdinal) {
      return false;
    }
    final order = plan(libraries.keys.toList(), file.fileType);
    if (order.length != libraries.length ||
        order.toSet().length != libraries.length ||
        !order.every(libraries.containsKey)) {
      return false;
    }
    final mapping = [
      0,
      for (final key in libraries.keys) order.indexOf(key) + 1,
    ];
    if (mapping.indexed.every((entry) => entry.$1 == entry.$2)) return false;
    if (table.symbolOffset < start ||
        table.symbolOffset + table.symbolCount * _nlistSize >
            table.stringsOffset) {
      return false;
    }
    var next = start;
    for (final field in [8, 16, 24, 32, 40]) {
      final offset = word(info + field);
      final length = word(info + field + 4);
      if (length == 0) continue;
      if (offset < next ||
          !MachOFile.rangeFits(offset, length, table.symbolOffset)) {
        return false;
      }
      next = offset + length;
      if (field == 8) continue;
      if (field == 40) {
        final trie = ExportTrieReader(file, offset, length);
        trie.exports();
        if (trie.hasReexports) return false;
        continue;
      }
      DyldBindStream(Uint8List.sublistView(file.bytes, offset, next)).read(
        <String>{},
        lazy: field == 32,
        weak: field == 24,
        onOrdinal: (ordinal, position, width) {
          if (field == 24 || ordinal >= mapping.length) {
            throw const FormatException();
          }
          final replacement = mapping[ordinal];
          if (replacement == ordinal) return;
          final target = offset + position;
          if (width == 0 && replacement <= 15) {
            edits[target] = 0x10 | replacement;
          } else if (width == 1 && replacement <= 127) {
            edits[target] = replacement;
          } else if (width == 2 && ordinal >= 128 && replacement >= 128) {
            edits[target] = 0x80 | (replacement & 127);
            edits[target + 1] = replacement >> 7;
          } else {
            throw const FormatException();
          }
        },
      );
    }
    for (var i = 0; i < table.symbolCount; i++) {
      final at = table.symbolOffset + i * _nlistSize;
      final type = file.bytes[at + 4];
      if (type & _stab != 0 || type & _external == 0) continue;
      if (type & _symbolType == 0x0c) return false;
      if (type & _symbolType != _undefined) continue;
      final index = at + _nlistDescriptionOffset + 1;
      final ordinal = file.bytes[index];
      if (ordinal == 0 || _isUnboundOrdinal(ordinal)) continue;
      if (ordinal >= mapping.length) return false;
      if (mapping[ordinal] != ordinal) edits[index] = mapping[ordinal];
    }
    final commands = BytesBuilder(copy: false);
    for (final key in order) {
      final cmd = libraries[key]!;
      commands.add(
        Uint8List.sublistView(file.bytes, cmd.offset, cmd.offset + cmd.size),
      );
    }
    file.bytes.setAll(libraries.values.first.offset, commands.takeBytes());
    edits.forEach((offset, value) => file.bytes[offset] = value);
    return true;
  }
}

const _foundation =
    '/System/Library/Frameworks/Foundation.framework/Foundation';
const _objc = '/usr/lib/libobjc.A.dylib';
const _system = '/usr/lib/libSystem.B.dylib';
const _swiftPrefix = '/usr/lib/swift/';

@internal
bool orderSwiftPmRuntimeDylibs(Uint8List bytes) =>
    _reorder(bytes, (names, type) {
      if (type != MachOConstants.mhDylib ||
          names.any((name) => name.startsWith(_swiftPrefix))) {
        return names;
      }
      final system = names.indexOf(_system);
      final objc = names.indexOf(_objc);
      final foundation = names.indexOf(_foundation);
      if (system < 0 || objc <= system || foundation != objc + 1) return names;
      return [
        ...names.take(objc),
        _foundation,
        _objc,
        ...names.skip(foundation + 1),
      ];
    });

@internal
bool orderFlutterRunnerDylibs(Uint8List bytes) => _reorder(
  bytes,
  (names, type) => type == 2 ? flutterRunnerLinkOrder(names) : names,
);

@internal
List<String> flutterRunnerLinkOrder(List<String> names) {
  const engine = '@rpath/Flutter.framework/Flutter';
  final foundation = names.indexOf(_foundation);
  final swift = names.indexWhere((name) => name.startsWith(_swiftPrefix));
  if (foundation < 0 ||
      swift <= foundation ||
      names.indexOf(_objc) <= foundation ||
      names.indexOf(_objc) >= swift ||
      names.indexOf(_system) <= foundation ||
      names.indexOf(_system) >= swift ||
      names.indexOf(engine) <= foundation ||
      names.indexOf(engine) >= swift) {
    return names;
  }
  var end = swift + 1;
  while (end < names.length &&
      names[end].startsWith(_swiftPrefix) &&
      names[end].compareTo(names[end - 1]) > 0) {
    end++;
  }
  while (end < names.length && names[end].startsWith('/usr/lib/lib')) {
    end++;
  }
  final automatic = names.sublist(foundation + 1, end)
    ..remove(_objc)
    ..remove(_system)
    ..remove(engine);
  if (automatic.any(
    (name) =>
        !name.startsWith('/System/Library/Frameworks/') &&
        !name.startsWith('/usr/lib/'),
  )) {
    return names;
  }
  automatic.sort();
  return [
    ...names.take(foundation + 1),
    _objc,
    _system,
    ...automatic,
    engine,
    ...names.skip(end),
  ];
}
