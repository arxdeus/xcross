// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

const _rtVersion = 16;
const _englishUnitedStates = 0x0409;
const _unicodeCodePage = 1200;

typedef _Resource = ({int type, int name, int language, Uint8List data});

/// Returns the PE [image] with a `VERSIONINFO` resource describing xcross.
///
/// `dart build cli` leaves the executable without product metadata, which
/// SignPath requires on every file it signs. The Dart runtime finds the AOT
/// snapshot through the section table, so the `.rsrc` section may grow as long
/// as the raw offsets of the sections behind it are updated. Virtual addresses
/// never change.
@internal
Uint8List stampWindowsVersionInfo(
  Uint8List image, {
  required String fileName,
  required String description,
  required String version,
}) {
  final data = ByteData.sublistView(image);
  int u16(int offset) => data.getUint16(offset, Endian.little);
  int u32(int offset) => data.getUint32(offset, Endian.little);

  final pe = u32(0x3C);
  if (u32(pe) != 0x00004550) throw const FormatException('not a PE image');
  final sectionCount = u16(pe + 6);
  final optional = pe + 24;
  final fileAlignment = u32(optional + 36);
  final sectionAlignment = u32(optional + 32);
  final directories = optional + (u16(optional) == 0x20B ? 112 : 96);
  // Both store raw file offsets that this function does not relocate.
  if (u32(pe + 12) != 0) throw const FormatException('PE has COFF symbols');
  if (u32(directories + 4 * 8) != 0) {
    throw const FormatException('PE is already signed');
  }

  final sectionTable = optional + u16(pe + 20);
  final sections = [
    for (var i = 0; i < sectionCount; i++) sectionTable + i * 40,
  ];
  final resourceRva = u32(directories + 2 * 8);
  final section = sections.firstWhere(
    (header) => resourceRva != 0 && u32(header + 12) == resourceRva,
    orElse: () => throw const FormatException('PE has no resource section'),
  );
  final rawStart = u32(section + 20);
  final rawSize = u32(section + 16);
  final rawEnd = rawStart + rawSize;

  final resources = [
    ..._readResources(
      Uint8List.sublistView(image, rawStart, rawEnd),
      resourceRva,
    ).where((resource) => resource.type != _rtVersion),
    (
      type: _rtVersion,
      name: 1,
      language: _englishUnitedStates,
      data: _versionInfo(
        fileName: fileName,
        description: description,
        version: version,
      ),
    ),
  ];
  final contents = _writeResources(resources, resourceRva);
  final virtualEnd = sections
      .map((header) => u32(header + 12))
      .where((address) => address > resourceRva)
      .fold(
        // A trailing resource section must keep SizeOfImage unchanged.
        _align(resourceRva + u32(section + 8), sectionAlignment),
        (end, address) => address < end ? address : end,
      );
  if (resourceRva + contents.length > virtualEnd) {
    throw const FormatException('no room for version info in the PE image');
  }

  final newRawSize = _align(contents.length, fileAlignment);
  final shift = newRawSize - rawSize;
  final result = Uint8List(image.length + shift)
    ..setRange(0, rawStart, image)
    ..setRange(rawStart, rawStart + contents.length, contents)
    ..setRange(rawStart + newRawSize, image.length + shift, image, rawEnd);
  final out = ByteData.sublistView(result);
  void put(int offset, int value) =>
      out.setUint32(offset, value, Endian.little);
  put(section + 8, contents.length);
  put(section + 16, newRawSize);
  put(directories + 2 * 8 + 4, contents.length);
  put(optional + 8, u32(optional + 8) + shift);
  // The loader ignores the checksum of ordinary executables. Zero means unset.
  put(optional + 64, 0);
  for (final header in sections) {
    final offset = u32(header + 20);
    if (offset >= rawEnd) put(header + 20, offset + shift);
  }
  return result;
}

int _align(int value, int alignment) =>
    (value + alignment - 1) ~/ alignment * alignment;

List<_Resource> _readResources(Uint8List section, int sectionRva) {
  final data = ByteData.sublistView(section);
  int u32(int offset) => data.getUint32(offset, Endian.little);

  List<(int, int)> entries(int directory) {
    if (data.getUint16(directory + 12, Endian.little) != 0) {
      throw const FormatException('named PE resources are not supported');
    }
    final count = data.getUint16(directory + 14, Endian.little);
    return [
      for (var i = 0; i < count; i++)
        (u32(directory + 16 + i * 8), u32(directory + 20 + i * 8) & 0x7FFFFFFF),
    ];
  }

  return [
    for (final (type, names) in entries(0))
      for (final (name, languages) in entries(names))
        for (final (language, leaf) in entries(languages))
          (
            type: type,
            name: name,
            language: language,
            data: Uint8List.sublistView(
              section,
              u32(leaf) - sectionRva,
              u32(leaf) - sectionRva + u32(leaf + 4),
            ),
          ),
  ];
}

/// Writes one type, name and language directory per resource.
Uint8List _writeResources(List<_Resource> resources, int sectionRva) {
  // Windows looks types up with a binary search.
  final sorted = [...resources]..sort((a, b) => a.type.compareTo(b.type));
  for (var i = 1; i < sorted.length; i++) {
    if (sorted[i].type == sorted[i - 1].type) {
      throw const FormatException('several PE resources share a type');
    }
  }
  const directorySize = 24; // A header plus one entry.
  final rootSize = 16 + sorted.length * 8;
  final leaves = rootSize + sorted.length * directorySize * 2;
  final offsets = <int>[];
  var end = leaves + sorted.length * 16;
  for (final resource in sorted) {
    end = _align(end, 8);
    offsets.add(end);
    end += resource.data.length;
  }

  final bytes = Uint8List(end);
  final out = ByteData.sublistView(bytes);
  void put(int offset, int value) =>
      out.setUint32(offset, value, Endian.little);
  out.setUint16(14, sorted.length, Endian.little);
  for (final (i, resource) in sorted.indexed) {
    final names = rootSize + i * directorySize * 2;
    final languages = names + directorySize;
    final leaf = leaves + i * 16;
    put(16 + i * 8, resource.type);
    put(20 + i * 8, 0x80000000 | names);
    out.setUint16(names + 14, 1, Endian.little);
    put(names + 16, resource.name);
    put(names + 20, 0x80000000 | languages);
    out.setUint16(languages + 14, 1, Endian.little);
    put(languages + 16, resource.language);
    put(languages + 20, leaf);
    put(leaf, sectionRva + offsets[i]);
    put(leaf + 4, resource.data.length);
    bytes.setAll(offsets[i], resource.data);
  }
  return bytes;
}

Uint8List _versionInfo({
  required String fileName,
  required String description,
  required String version,
}) {
  final core = RegExp(r'^(\d+)\.(\d+)\.(\d+)').firstMatch(version);
  final [major, minor, patch] = [
    for (var i = 1; i <= 3; i++) int.parse(core?[i] ?? '0'),
  ];
  final fixed = Uint32List.fromList([
    0xFEEF04BD,
    0x00010000,
    // File version, then product version.
    for (var i = 0; i < 2; i++) ...[major << 16 | minor, patch << 16],
    0x3F,
    0,
    0x00040004, // VOS_NT_WINDOWS32
    1, // VFT_APP
    0,
    0,
    0,
  ]);
  final strings = {
    'CompanyName': 'xcross',
    'FileDescription': description,
    'FileVersion': version,
    'InternalName': fileName.split('.').first,
    'LegalCopyright': 'Copyright (C) 2026 Artemis Kushner. AGPL-3.0-only.',
    'OriginalFilename': fileName,
    'ProductName': 'xcross',
    'ProductVersion': version,
  };
  return _block(
    'VS_VERSION_INFO',
    value: fixed.buffer.asUint8List(),
    children: [
      _block(
        'StringFileInfo',
        text: true,
        children: [
          _block(
            '040904B0',
            text: true,
            children: [
              for (final MapEntry(:key, :value) in strings.entries)
                _block(key, text: true, value: _utf16(value)),
            ],
          ),
        ],
      ),
      _block(
        'VarFileInfo',
        text: true,
        children: [
          _block(
            'Translation',
            value: Uint16List.fromList([
              _englishUnitedStates,
              _unicodeCodePage,
            ]).buffer.asUint8List(),
          ),
        ],
      ),
    ],
  );
}

Uint8List _utf16(String text) =>
    Uint16List.fromList([...text.codeUnits, 0]).buffer.asUint8List();

/// One node of the version tree: length, value length, type, key, value and
/// children, with the value and every child aligned to four bytes.
Uint8List _block(
  String key, {
  Uint8List? value,
  bool text = false,
  List<Uint8List> children = const [],
}) {
  final bytes = BytesBuilder();
  void pad() => bytes.add(Uint8List(_align(bytes.length, 4) - bytes.length));
  final valueLength = value?.length ?? 0;
  bytes
    ..add(Uint8List(6))
    ..add(_utf16(key));
  if (value != null) {
    pad();
    bytes.add(value);
  }
  for (final child in children) {
    pad();
    bytes.add(child);
  }
  final result = bytes.takeBytes();
  ByteData.sublistView(result)
    ..setUint16(0, result.length, Endian.little)
    // Text values are measured in UTF-16 units, binary ones in bytes.
    ..setUint16(2, text ? valueLength ~/ 2 : valueLength, Endian.little)
    ..setUint16(4, text ? 1 : 0, Endian.little);
  return result;
}
