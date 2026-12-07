// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

/// The `actool` (Xcode 26) algorithms for the CoreUI index structures of an
/// `Assets.car`: facet identifiers, the rendition key format and the
/// `BITMAPKEYS` per-facet attribute bitmaps.
@internal
abstract final class CarIndex {
  /// Attributes every key format starts with: appearance, localization,
  /// scale, idiom, subtype.
  static const baseAttributes = [7, 13, 12, 15, 16];

  /// Attributes `actool` includes only when some rendition has a non-zero
  /// value for them, in `actool`'s order: dimension2, dimension1,
  /// deployment target, display gamut, direction, horizontal and vertical
  /// size class, graphics class, memory class.
  static const optionalAttributes = [9, 8, 25, 24, 4, 20, 21, 23, 22];

  /// Attributes every key format ends with: identifier, element, part.
  static const tailAttributes = [17, 1, 2];

  /// iOS device subtype -> `BITMAPKEYS` bit index
  /// (`+[CUINamedRenditionInfo subtypeToIndexWithPlatform:andInput:]` for
  /// the `ios` platform). CoreUI aborts on subtypes missing here.
  static const iosSubtypeIndex = {
    0: 0,
    163: 5,
    568: 1,
    569: 2,
    570: 3,
    1792: 16,
    2160: 21,
    2224: 10,
    2266: 25,
    2340: 18,
    2360: 20,
    2388: 15,
    2420: 7,
    2436: 11,
    2532: 22,
    2556: 29,
    2622: 13,
    2688: 12,
    2732: 4,
    2736: 31,
    2752: 8,
    2778: 19,
    2796: 30,
    2868: 14,
    3024: 6,
    32401: 17,
  };

  /// Attributes whose `BITMAPKEYS` word is always all ones (CoreUI mask
  /// `0x100600E6`): element, part, 5, value, appearance, identifier,
  /// previous value, 28.
  static const _allOnes = {1, 2, 5, 6, 7, 17, 18, 28};

  /// Facet identifiers for [names], as `actool`'s
  /// `IBICCoreThemeDocumentImageIDGenerator` assigns them: a djb2-like hash
  /// of the UTF-16 name folded to 16 bits, names processed in UTF-16 order,
  /// collisions resolved by probing from the XOR fold.
  static Map<String, int> facetIdentifiers(Iterable<String> names) {
    final sorted = names.toSet().toList()..sort();
    if (sorted.length >= 0x8000) {
      throw ArgumentError('too many assets (${sorted.length})');
    }
    final used = <int>{};
    final out = <String, int>{};
    for (final name in sorted) {
      var h = 100823;
      for (final unit in name.codeUnits) {
        h = h * 33 + unit; // wraps mod 2^64 like actool's uint64_t
      }
      final p0 = h & 0xFFFF;
      final p1 = (h >> 16) & 0xFFFF;
      final p2 = (h >> 32) & 0xFFFF;
      final p3 = (h >> 48) & 0xFFFF;
      var id = (((p0 * 33 + p1) * 33 + p2) * 33 + p3) & 0xFFFF;
      if (used.contains(id)) {
        final xor = p0 ^ p1 ^ p2 ^ p3;
        var k = 0;
        do {
          k++;
          id = xor + k;
          if (id > 0xFFFF) id -= 0xFFFF;
        } while (used.contains(id));
      }
      used.add(id);
      out[name] = id;
    }
    return out;
  }

  /// The key format `actool` writes for [renditions] (attribute -> value
  /// maps; missing attributes are 0).
  static List<int> keyFormat(Iterable<Map<int, int>> renditions) => [
    ...baseAttributes,
    for (final attribute in optionalAttributes)
      if (renditions.any((r) => (r[attribute] ?? 0) != 0)) attribute,
    ...tailAttributes,
  ];

  /// The `BITMAPKEYS` value of one facet: `[1, 0, 4 + 4n, n, word...]`
  /// (little-endian u32) with one 32-bit presence mask per [format]
  /// attribute over the facet's [renditions].
  ///
  /// Every subtype must be a key of [iosSubtypeIndex].
  static Uint8List bitmapKey(
    List<int> format,
    Iterable<Map<int, int>> renditions,
  ) {
    final n = format.length;
    final words = List.filled(n, 0);
    for (final (i, attribute) in format.indexed) {
      if (_allOnes.contains(attribute)) words[i] = 0xFFFFFFFF;
    }
    for (final rendition in renditions) {
      for (final (i, attribute) in format.indexed) {
        if (_allOnes.contains(attribute)) continue;
        var value = rendition[attribute] ?? 0;
        if (attribute == 13) {
          value = value != 0 ? 1 : 0;
        } else if (attribute == 16) {
          // Callers reject unknown subtypes before building the car.
          value = iosSubtypeIndex[value]!;
        }
        final bit = 32 * i + value;
        if (bit < 32 * n) words[bit >> 5] |= 1 << (bit & 31);
      }
    }
    final data = ByteData(16 + 4 * n)
      ..setUint32(0, 1, Endian.little)
      ..setUint32(4, 0, Endian.little)
      ..setUint32(8, 4 + 4 * n, Endian.little)
      ..setUint32(12, n, Endian.little);
    for (final (i, word) in words.indexed) {
      data.setUint32(16 + 4 * i, word, Endian.little);
    }
    return data.buffer.asUint8List();
  }
}
