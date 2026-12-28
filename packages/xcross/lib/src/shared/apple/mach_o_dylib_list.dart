// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/flutter/build/internal/native_asset_linkage.dart';

const _loadDylib = 0x0c;
const _loadWeakDylib = 0x8000_0018;
const _reexportDylib = 0x8000_001f;
const _loadUpwardDylib = 0x8000_0023;
const _lazyLoadDylib = 0x20;
const _codeSignature = 0x1d;
const _chainedFixups = 0x8000_0034;
const _dyldInfoCommands = {
  MachOConstants.lcDyldInfo,
  MachOConstants.lcDyldInfoOnly,
};
const _twoLevelNamespace = 0x80;
const _dylibHeaderSize = 24;
const _swiftRuntime = '/usr/lib/swift/';

/// Ordinals from here up are special (self, main executable, flat lookup).
const _firstSpecialOrdinal = 0xf0;

/// Rewrites the dylib list of an image linked by LLD to the one Apple's
/// linker writes for the same inputs:
///
/// * LLD counts references before it strips dead code, so a framework used
///   only by stripped code keeps its load command. Apple's linker drops an
///   autolinked system library nothing in the output refers to.
/// * A deployment target equal to the end of a `$ld$previous$` range still
///   selects the previous library in LLD. Apple's range excludes its end.
/// * Libraries named on the command line come first in that order, then
///   autolinked ones sorted by install name, then libraries that exist only
///   through `$ld$previous$`.
///
/// [explicit] holds the install names given on the command line, in order.
/// They are never dropped. [readStub] returns the text of the SDK stub for an
/// install name, or null. Returns null when [bytes] need no change or have a
/// layout this does not handle.
@internal
Uint8List? matchAppleDylibList(
  Uint8List bytes, {
  required List<String> explicit,
  required String? Function(String installName) readStub,
  Iterable<String> movedSwiftLibraries = const [],
}) {
  // Classic bind opcodes cannot always hold a larger ordinal in place.
  // Dropping only lowers ordinals, so it still works when sorting does not.
  for (final sorted in [true, false]) {
    final copy = Uint8List.fromList(bytes);
    try {
      final image = DylibListImage(
        MachOFile.parse(
          copy,
          invalid: (message) => throw FormatException(message),
        ),
      );
      if (!image.read()) return null;
      image.restoreMovedLibraries(movedSwiftLibraries, readStub);
      final kept = image.libraries.where((library) {
        final isSystem =
            library.name.startsWith('/System/') ||
            library.name.startsWith('/usr/lib/');
        return !isSystem ||
            library.isPinned ||
            library.isReferenced ||
            explicit.contains(library.name);
      }).toList();
      if (kept.isEmpty) return null;
      final order = sorted ? _appleOrder(kept, explicit, readStub) : kept;
      return image.write(order) ? copy : null;
    } on OrdinalDoesNotFit {
      continue;
    } on FormatException {
      return null;
    }
  }
  return null;
}

List<LinkedDylib> _appleOrder(
  List<LinkedDylib> libraries,
  List<String> explicit,
  String? Function(String) readStub,
) {
  if (libraries.any((library) => library.isPinned)) return libraries;
  bool isPrevious(String name) {
    if (!name.startsWith(_swiftRuntime)) return false;
    final stub = readStub(name);
    return stub != null && !stub.contains('symbols:');
  }

  final named = <LinkedDylib>[];
  for (final name in explicit) {
    named.addAll(libraries.where((l) => l.name == name && !named.contains(l)));
  }
  final automatic = <LinkedDylib>[];
  final previous = <LinkedDylib>[];
  for (final library in libraries) {
    if (named.contains(library)) continue;
    (isPrevious(library.name) ? previous : automatic).add(library);
  }
  int byName(LinkedDylib a, LinkedDylib b) => a.name.compareTo(b.name);
  return [...named, ...automatic..sort(byName), ...previous..sort(byName)];
}

@internal
final class OrdinalDoesNotFit implements Exception {
  const OrdinalDoesNotFit();
}

@internal
final class LinkedDylib {
  LinkedDylib(this.name, this.type, this.command);

  final String name;
  int type;
  Uint8List command;

  /// Re-exported, upward and lazy libraries are never moved or dropped.
  bool get isPinned => type != _loadDylib && type != _loadWeakDylib;
  final references = <DylibReference>[];
  bool get isReferenced => references.isNotEmpty;
}

/// One place that stores a library ordinal.
@internal
final class DylibReference {
  const DylibReference(
    this.symbol, {
    required this.isWeak,
    required this.canMove,
    required this.write,
  });

  final String symbol;
  final bool isWeak;

  /// Whether [symbol] can be bound to a library of its own.
  final bool canMove;
  final void Function(int ordinal) write;
}

@internal
final class DylibListImage {
  DylibListImage(this.file);

  final MachOFile file;
  final libraries = <LinkedDylib>[];
  late final int _start;
  late final int _end;
  int? _platform;
  int? _minimumOs;

  int _word(int offset) {
    if (offset < 0 || offset + 4 > file.bytes.length) {
      throw const FormatException('truncated Mach-O');
    }
    return file.data.getUint32(offset, Endian.little);
  }

  bool read() {
    if (file.cpuType != MachOConstants.cpuTypeArm64 ||
        (file.fileType != 2 && file.fileType != MachOConstants.mhDylib) ||
        _word(24) & _twoLevelNamespace == 0) {
      return false;
    }
    final dylibs = <MachOLoadCommand>[];
    MachOLoadCommand? symbols;
    MachOLoadCommand? chained;
    MachOLoadCommand? info;
    for (final command in file.commands) {
      switch (command.type) {
        case _codeSignature:
          return false;
        case _loadDylib ||
            _loadWeakDylib ||
            _reexportDylib ||
            _loadUpwardDylib ||
            _lazyLoadDylib:
          dylibs.add(command);
        case MachOConstants.lcSymtab:
          symbols = command;
        case _chainedFixups:
          chained = command;
        case MachOConstants.lcBuildVersion when command.size >= 24:
          _platform = _word(command.offset + 8);
          _minimumOs = _word(command.offset + 12);
        case final type when _dyldInfoCommands.contains(type):
          info = command;
      }
    }
    if (dylibs.isEmpty ||
        symbols == null ||
        (chained == null) == (info == null) ||
        dylibs.length >= _firstSpecialOrdinal) {
      return false;
    }
    for (final (index, command) in dylibs.indexed) {
      if (command.index != dylibs.first.index + index) return false;
      if (command.size < _dylibHeaderSize) return false;
      final offset = _word(command.offset + 8);
      if (offset < _dylibHeaderSize || offset >= command.size) return false;
      libraries.add(
        LinkedDylib(
          file.nullTerminatedString(
            command.offset + offset,
            command.offset + command.size,
            'unterminated library name',
          ),
          command.type,
          Uint8List.fromList(
            Uint8List.sublistView(
              file.bytes,
              command.offset,
              command.offset + command.size,
            ),
          ),
        ),
      );
    }
    _start = dylibs.first.offset;
    _end = dylibs.last.offset + dylibs.last.size;
    _readSymbols(symbols);
    if (chained != null) _readChainedImports(chained);
    if (info != null) _readBindOpcodes(info);
    return true;
  }

  LinkedDylib? _library(int ordinal) {
    if (ordinal == 0 || ordinal >= _firstSpecialOrdinal) return null;
    if (ordinal > libraries.length) {
      throw const FormatException('invalid library ordinal');
    }
    return libraries[ordinal - 1];
  }

  void _readSymbols(MachOLoadCommand command) {
    final table = file.parseSymbolTable(command);
    for (var i = 0; i < table.symbolCount; i++) {
      final symbol = table.symbolAt(i);
      final isStab = symbol.type & 0xe0 != 0;
      final isUndefined = symbol.type & 0x0e == 0;
      final isExternal = symbol.type & 1 != 0;
      if (isStab || !isUndefined || !isExternal) continue;
      final description = table.symbolOffset + i * 16 + 6;
      final position = description + 1;
      _library(file.bytes[position])?.references.add(
        DylibReference(
          table.symbolName(i, symbol),
          isWeak: file.data.getUint16(description, Endian.little) & 0x40 != 0,
          canMove: true,
          write: (ordinal) => file.bytes[position] = ordinal,
        ),
      );
    }
  }

  void _readChainedImports(MachOLoadCommand command) {
    if (command.size < 16) throw const FormatException('invalid fixups');
    final header = _word(command.offset + 8);
    final end = header + _word(command.offset + 12);
    if (end > file.bytes.length || header + 28 > end) {
      throw const FormatException('invalid fixups');
    }
    final imports = header + _word(header + 8);
    final names = header + _word(header + 12);
    final count = _word(header + 16);
    final format = _word(header + 20);
    final size = switch (format) {
      1 => 4,
      2 => 8,
      3 => 16,
      _ => throw const FormatException('unknown import format'),
    };
    if (_word(header + 24) != 0 || imports + count * size > names) {
      throw const FormatException('unsupported fixups');
    }
    for (var i = 0; i < count; i++) {
      final position = imports + i * size;
      final word = _word(position);
      final wide = format == 3;
      final raw = word & (wide ? 0xffff : 0xff);
      // Special ordinals are negative, so they fill the wide field.
      final ordinal = wide && raw >= 0xfff0 ? raw & 0xff : raw;
      final name = names + (wide ? _word(position + 4) : word >> 9);
      _library(ordinal)?.references.add(
        DylibReference(
          file.nullTerminatedString(name, end, 'unterminated import'),
          isWeak: word & (wide ? 0x10000 : 0x100) != 0,
          canMove: true,
          write: (ordinal) => file.bytes[position] = ordinal,
        ),
      );
    }
  }

  void _readBindOpcodes(MachOLoadCommand command) {
    if (command.size < 48) throw const FormatException('invalid dyld info');
    for (final field in [16, 32]) {
      final start = _word(command.offset + field);
      final length = _word(command.offset + field + 4);
      if (length == 0) continue;
      if (!MachOFile.rangeFits(start, length, file.bytes.length)) {
        throw const FormatException('invalid bind opcodes');
      }
      DyldBindStream(
        Uint8List.sublistView(file.bytes, start, start + length),
      ).read(
        <String>{},
        lazy: field == 32,
        weak: false,
        onOrdinal: (ordinal, offset, width) {
          final position = start + offset;
          _library(ordinal)?.references.add(
            DylibReference(
              '',
              isWeak: false,
              canMove: false,
              write: (value) => _writeOpcode(position, width, value),
            ),
          );
        },
      );
    }
  }

  void _writeOpcode(int position, int width, int ordinal) {
    if (width == 0 && ordinal <= 15) {
      file.bytes[position] = 0x10 | ordinal;
    } else if (width == 1 && ordinal <= 127) {
      file.bytes[position] = ordinal;
    } else if (width == 2) {
      file.bytes[position] = 0x80 | (ordinal & 127);
      file.bytes[position + 1] = ordinal >> 7;
    } else {
      throw const OrdinalDoesNotFit();
    }
  }

  /// Binds symbols to their own library when the deployment target is the end
  /// of the range in which the SDK places them in an earlier one.
  void restoreMovedLibraries(
    Iterable<String> candidates,
    String? Function(String) readStub,
  ) {
    final platform = _platform;
    final minimumOs = _minimumOs;
    if (platform == null || minimumOs == null) return;
    for (final name in candidates) {
      final stub = readStub(name);
      if (stub == null) continue;
      for (final match in _previousLibrary.allMatches(stub)) {
        if (int.parse(match[2]!) != platform ||
            _packedVersion(match[3]!) != minimumOs) {
          continue;
        }
        final old = libraries.where((l) => l.name == match[1]).firstOrNull;
        if (old == null || old.isPinned) continue;
        final oldStub = readStub(old.name);
        if (oldStub == null) continue;
        final moved = old.references
            .where(
              (reference) =>
                  reference.canMove &&
                  _exports(stub, reference.symbol) &&
                  !_exports(oldStub, reference.symbol),
            )
            .toList();
        if (moved.isEmpty) continue;
        var library = libraries.where((l) => l.name == name).firstOrNull;
        if (library == null) {
          library = LinkedDylib(name, _loadDylib, _dylibCommand(name, stub));
          libraries.add(library);
        }
        library.references.addAll(moved);
        old.references.removeWhere(moved.contains);
        for (final changed in [library, old]) {
          final isWeak =
              changed.references.isNotEmpty &&
              changed.references.every((reference) => reference.isWeak);
          changed.type = isWeak ? _loadWeakDylib : _loadDylib;
        }
      }
    }
  }

  /// Writes [order] as the library list. Returns whether anything changed.
  bool write(List<LinkedDylib> order) {
    final commands = BytesBuilder();
    for (final library in order) {
      ByteData.sublistView(
        library.command,
      ).setUint32(0, library.type, Endian.little);
      commands.add(library.command);
    }
    final replacement = commands.takeBytes();
    final current = Uint8List.sublistView(file.bytes, _start, _end);
    if (_equal(replacement, current)) return false;

    final commandsSize = _word(20);
    final commandsEnd = MachOConstants.headerSize64 + commandsSize;
    final delta = replacement.length - current.length;
    if (commandsEnd + delta > _firstContentOffset()) return false;
    for (final (index, library) in order.indexed) {
      for (final reference in library.references) {
        reference.write(index + 1);
      }
    }
    final tail = Uint8List.fromList(
      Uint8List.sublistView(file.bytes, _end, commandsEnd),
    );
    final loaded = file.commands
        .where((c) => c.offset >= _start && c.offset < _end)
        .length;
    file.bytes
      ..setAll(_start, replacement)
      ..setAll(_start + replacement.length, tail);
    if (delta < 0) {
      file.bytes.fillRange(commandsEnd + delta, commandsEnd, 0);
    }
    file.data
      ..setUint32(
        16,
        file.commands.length - loaded + order.length,
        Endian.little,
      )
      ..setUint32(20, commandsSize + delta, Endian.little);
    return true;
  }

  int _firstContentOffset() {
    var first = file.bytes.length;
    final segments = file.commands.where(
      (command) => command.type == MachOConstants.lcSegment64,
    );
    for (final section in file.parseSections(segments)) {
      if (section.fileOffset > 0 &&
          section.size > 0 &&
          section.fileOffset < first) {
        first = section.fileOffset;
      }
    }
    return first;
  }
}

// `$ld$previous$<library>$<compatibility>$<platform>$<start>$<end>$<symbol>$`
// with no symbol covers every export of the stub.
final _previousLibrary = RegExp(
  r"\$ld\$previous\$([^$'\s]+)\$[^$'\s]*\$(\d+)\$[\d.]+\$([\d.]+)\$\$",
);

bool _exports(String stub, String symbol) =>
    symbol.isNotEmpty &&
    RegExp(
      "(?:^|[\\s'\",\\[])${RegExp.escape(symbol)}(?:[\\s'\",\\]]|\$)",
    ).hasMatch(stub);

Uint8List _dylibCommand(String name, String stub) {
  int version(String key) {
    final match = RegExp(
      '^$key:\\s*([\\d.]+)',
      multiLine: true,
    ).firstMatch(stub);
    return match == null ? 0x10000 : _packedVersion(match[1]!);
  }

  final path = utf8.encode(name);
  final command = Uint8List((_dylibHeaderSize + path.length + 1 + 7) & ~7);
  ByteData.sublistView(command)
    ..setUint32(4, command.length, Endian.little)
    ..setUint32(8, _dylibHeaderSize, Endian.little)
    ..setUint32(12, 2, Endian.little)
    ..setUint32(16, version('current-version'), Endian.little)
    ..setUint32(20, version('compatibility-version'), Endian.little);
  return command..setAll(_dylibHeaderSize, path);
}

int _packedVersion(String version) {
  final parts = version.split('.').map(int.tryParse).toList();
  int part(int index) => index < parts.length ? parts[index] ?? 0 : 0;
  return part(0) << 16 | part(1) << 8 | part(2);
}

bool _equal(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Finds the install names of libraries named by linker arguments.
@internal
final class ExplicitDylibNames {
  ExplicitDylibNames({
    required this.sdkPath,
    required this.fileSystem,
    required this.paths,
  });

  final String sdkPath;
  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final _stubs = <String, String?>{};

  /// The SDK stub for [installName], or null.
  String? readStub(String installName) => _stubs.putIfAbsent(installName, () {
    if (!installName.startsWith('/')) return null;
    final name = installName.endsWith('.dylib')
        ? installName.substring(0, installName.length - '.dylib'.length)
        : installName;
    final file = fileSystem.file(
      paths.joinAll([sdkPath, ...'$name.tbd'.substring(1).split('/')]),
    );
    try {
      return file.existsSync() ? file.readAsStringSync() : null;
    } on FileSystemException {
      return null;
    }
  });

  /// Install names of the Swift libraries in the SDK.
  List<String> swiftLibraries() {
    final directory = fileSystem.directory(
      paths.join(sdkPath, 'usr', 'lib', 'swift'),
    );
    try {
      if (!directory.existsSync()) return const [];
      return [
        for (final entry in directory.listSync())
          if (paths.basename(entry.path) case final name
              when name.startsWith('lib') && name.endsWith('.tbd'))
            '$_swiftRuntime${paths.basenameWithoutExtension(name)}.dylib',
      ]..sort();
    } on FileSystemException {
      return const [];
    }
  }

  /// Install names of system libraries in [arguments], in order.
  List<String> resolve(List<String> arguments) {
    final names = <String>{};
    final flags = [
      for (final argument in arguments)
        if (argument != '-Xlinker')
          if (argument.startsWith('-Wl,'))
            ...argument.substring('-Wl,'.length).split(',')
          else
            argument,
    ];
    for (var i = 0; i < flags.length; i++) {
      final flag = flags[i];
      final hasValue = i + 1 < flags.length;
      if (_frameworkFlags.contains(flag) && hasValue) {
        names.addAll(_framework(flags[++i].split(',').first));
      } else if (_libraryFlags.contains(flag) && hasValue) {
        names.addAll(_path(flags[++i]));
      } else if (_linkedLibrary.firstMatch(flag) case final match?) {
        names.addAll(_library(match[1]!));
      } else {
        names.addAll(_path(flag));
      }
    }
    return names.toList();
  }

  static const _frameworkFlags = {
    '-framework',
    '-weak_framework',
    '-needed_framework',
    '-reexport_framework',
    '-upward_framework',
  };
  static const _libraryFlags = {
    '-weak_library',
    '-needed_library',
    '-reexport_library',
    '-upward_library',
  };
  static final _linkedLibrary = RegExp(r'^-(?:weak-|needed-|reexport-)?l(.+)$');
  static final _installName = RegExp(
    "^install-name:\\s*['\"]?([^'\"\\s]+)",
    multiLine: true,
  );

  List<String> _framework(String name) => [
    '/System/Library/Frameworks/$name.framework/$name',
    '@rpath/$name.framework/$name',
  ];

  List<String> _library(String name) {
    for (final directory in const ['/usr/lib/', _swiftRuntime]) {
      final stub = readStub('${directory}lib$name.dylib');
      if (stub == null) continue;
      if (_installName.firstMatch(stub) case final match?) return [match[1]!];
    }
    return _product(name);
  }

  List<String> _path(String path) {
    final extension = paths.extension(path);
    if (extension != '.dylib' && extension != '.tbd') return const [];
    final name = paths.basenameWithoutExtension(path);
    if (!name.startsWith('lib')) return const [];
    final library = name.substring('lib'.length);
    return extension == '.tbd' ? _library(library) : _product(library);
  }

  // A SwiftPM dynamic product is linked as a dylib but embedded as a framework.
  static List<String> _product(String name) => [
    '@rpath/lib$name.dylib',
    '@rpath/$name.framework/$name',
  ];
}
