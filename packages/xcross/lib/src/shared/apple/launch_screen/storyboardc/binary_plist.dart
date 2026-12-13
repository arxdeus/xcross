// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';

@internal
final class BinaryPlist {
  const BinaryPlist._();

  static Uint8List write(Map<String, Object> root) =>
      _encode(root, intern: false);

  static Uint8List writeInfo(Map<String, Object?> root) {
    try {
      return _encode(root, intern: true);
    } on FormatException {
      final data = PropertyListSerialization.dataWithPropertyList(root);
      return Uint8List.sublistView(data);
    }
  }

  static Uint8List _encode(Map<String, Object?> root, {required bool intern}) {
    final objects = <List<int>?>[];
    final refs = <int, List<int>>{};
    final scalars = <Object, int>{};

    int emit(Object? value) {
      final index = objects.length;
      if (intern && (value is String || value is int)) {
        final existing = scalars.putIfAbsent(value!, () => index);
        if (existing != index) return existing;
      }
      objects.add(null);
      switch (value) {
        case final Map<Object?, Object?> map:
          objects[index] = _header(0xd0, map.length);
          refs[index] = [...map.keys.map(emit), ...map.values.map(emit)];
        case final List<Object?> list:
          objects[index] = _header(0xa0, list.length);
          refs[index] = list.map(emit).toList();
        case final String s:
          if (s.codeUnits.any((unit) => unit > 127)) {
            throw const FormatException('Non-ASCII string');
          }
          objects[index] = _string(s);
        case final bool flag:
          objects[index] = [if (flag) 0x09 else 0x08];
          return scalars.putIfAbsent(flag, () => index);
        case final int n when n >= 0 && n < 256:
          objects[index] = [0x10, n];
        default:
          throw FormatException('Unsupported plist type: ${value.runtimeType}');
      }
      return index;
    }

    emit(root);
    final total = objects.length;
    if (total > 0xffff) throw const FormatException('Too many plist objects');
    final refSize = total <= 0xff ? 1 : 2;
    final body = BytesBuilder()..add(ascii.encode('bplist00'));
    final offsets = <int>[];
    for (var i = 0; i < total; i++) {
      offsets.add(body.length);
      body.add(objects[i]!);
      for (final r in refs[i] ?? const <int>[]) {
        if (refSize == 2) body.addByte(r >> 8);
        body.addByte(r & 0xff);
      }
    }
    final tableOffset = body.length;
    if (tableOffset > 0xffff) {
      throw const FormatException('Large plist offsets');
    }
    final offsetSize = tableOffset <= 0xff ? 1 : 2;
    for (final o in offsets) {
      if (offsetSize == 2) body.addByte(o >> 8);
      body.addByte(o & 0xff);
    }
    final trailer = ByteData(32)
      ..setUint8(6, offsetSize)
      ..setUint8(7, refSize)
      ..setUint64(8, total)
      ..setUint64(24, tableOffset);
    body.add(trailer.buffer.asUint8List());
    return body.toBytes();
  }

  static List<int> _header(int marker, int length) {
    if (length > 255) throw const FormatException('Large plist item');
    return length < 15 ? [marker | length] : [marker | 0x0f, 0x10, length];
  }

  static List<int> _string(String s) => [
    ..._header(0x50, s.length),
    ...ascii.encode(s),
  ];
}
