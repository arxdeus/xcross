// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bom_writer.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/car_index.dart';

import 'assets_car_writer_test.dart';

List<int> _words(Uint8List value) => [
  for (var i = 0; i < value.length ~/ 4; i++)
    ByteData.sublistView(value).getUint32(i * 4, Endian.little),
];

void main() {
  group('facetIdentifiers', () {
    test('match actool (Xcode 26.6) for single names', () {
      // name -> NameIdentifier that actool wrote, each name compiled alone.
      const expected = {
        'AppIcon': 6849,
        'Pic': 3531,
        'a': 41674,
        'b': 12075,
        'c': 48012,
        'd': 18413,
        'x': 16257,
        'Z': 52259,
        'A': 5802,
        '0': 50233,
        '1': 20634,
        'aa': 38692,
        'ab': 9093,
        'ba': 44965,
        'abc': 5365,
        'AppIcon2': 21817,
        'AltIcon': 11829,
        'Hello World': 61896,
        'foo-bar': 14204,
        '\u00e9': 13906,
        '\u00f1ame': 41516,
        'longname_with_many_chars_123456789': 49445,
        'Folder/Inner': 35623,
        'MyColor': 44959,
      };
      for (final MapEntry(:key, :value) in expected.entries) {
        expect(CarIndex.facetIdentifiers([key]), {key: value}, reason: key);
      }
    });

    test('resolve collisions like actool', () {
      // All four share hash 41477; actool probes from the XOR fold.
      expect(CarIndex.facetIdentifiers(['kaol', 'hkcr', 'baga', 'aeae']), {
        'aeae': 41477,
        'baga': 54226,
        'hkcr': 44560,
        'kaol': 8746,
      });
      // UTF-16 order: 'Cae' sorts before 'aFa' and keeps the hash.
      expect(CarIndex.facetIdentifiers(['aFa', 'Cae']), {
        'Cae': 19991,
        'aFa': 41864,
      });
    });
  });

  group('keyFormat', () {
    test('keeps only optional attributes with a non-zero value', () {
      expect(
        CarIndex.keyFormat([
          {12: 1},
        ]),
        [7, 13, 12, 15, 16, 17, 1, 2],
      );
      expect(
        CarIndex.keyFormat([
          {9: 0, 22: 2},
          {8: 1, 25: 5, 24: 1, 4: 4, 20: 1, 21: 2, 23: 3},
          {9: 3},
        ]),
        [7, 13, 12, 15, 16, 9, 8, 25, 24, 4, 20, 21, 23, 22, 17, 1, 2],
      );
    });
  });

  group('bitmapKey', () {
    test('matches actool for a legacy Flutter app icon', () {
      const format = [7, 13, 12, 15, 16, 9, 17, 1, 2];
      final renditions = [
        for (final idiom in [1, 2, 6])
          for (var size = 0; size <= 8; size++)
            {7: 1, 12: 1 + size % 3, 15: idiom, 9: size, 17: 6849},
        {12: 2, 15: 1, 16: 1792, 9: 7, 17: 6849},
      ];
      expect(_words(CarIndex.bitmapKey(format, renditions)), [
        1, 0, 40, 9, //
        0xFFFFFFFF, 1, 0xE, 0x46, 0x10001, 0x1FF,
        0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF,
      ]);
    });

    test('maps localization and subtypes', () {
      const format = [7, 13, 12, 15, 16, 17, 1, 2];
      expect(
        _words(
          CarIndex.bitmapKey(format, [
            {12: 2, 15: 1},
            {12: 2, 15: 1, 16: 568, 13: 25626},
          ]),
        ).sublist(4),
        [0xFFFFFFFF, 3, 4, 2, 3, 0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF],
      );
    });
  });

  group('BomWriter trees', () {
    for (final count in [0, 1, 126, 127, 400, 126 * 127 + 5]) {
      test('inline tree with $count entries reads back in order', () {
        final bom = BomWriter();
        final entries = [
          for (var i = 0; i < count; i++)
            (i * 3 + 1, Uint8List.fromList([i & 0xFF, i >> 8])),
        ];
        bom.addVariable('BITMAPKEYS', bom.addInlineTree(entries));
        final read = BomTestReader(bom.build()).inlineTree('BITMAPKEYS');
        expect(
          [for (final (k, _) in read) k],
          [for (final (k, _) in entries) k],
        );
        expect(
          [for (final (_, v) in read) v],
          [for (final (_, v) in entries) v],
        );
      });
    }

    test('keyed tree splits more than one page', () {
      final bom = BomWriter();
      final entries = [
        for (var i = 0; i < 1200; i++)
          (
            Uint8List.fromList([i >> 8, i & 0xFF]),
            Uint8List.fromList([i & 0xFF]),
          ),
      ];
      final tree = bom.openTree();
      bom
        ..fillTree(tree, entries, bisect: true)
        ..addVariable('RENDITIONS', tree.tree);
      final read = BomTestReader(bom.build()).tree('RENDITIONS');
      expect([for (final (k, _) in read) k], [for (final (k, _) in entries) k]);
    });
  });
}
