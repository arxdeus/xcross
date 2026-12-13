// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:image_codec/shared/bitmap_source.dart';
import 'package:image_codec/shared/vector/vector_image.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/asset_catalog/assets_car_writer.dart';

import 'lzfse_writer_test.dart';

/// Minimal BOM reader used only to check the writer's output.
@internal
final class BomTestReader {
  BomTestReader(this.bytes) : data = ByteData.sublistView(bytes) {
    expect(String.fromCharCodes(bytes, 0, 8), 'BOMStore');
    final indexOffset = data.getUint32(16);
    final count = data.getUint32(indexOffset);
    for (var i = 0; i < count; i++) {
      blocks.add((
        data.getUint32(indexOffset + 4 + i * 8),
        data.getUint32(indexOffset + 8 + i * 8),
      ));
    }
    var p = data.getUint32(24);
    final varCount = data.getUint32(p);
    p += 4;
    for (var i = 0; i < varCount; i++) {
      final index = data.getUint32(p);
      final length = bytes[p + 4];
      variables[String.fromCharCodes(bytes, p + 5, p + 5 + length)] = index;
      p += 5 + length;
    }
  }

  final Uint8List bytes;
  final ByteData data;
  final List<(int, int)> blocks = [];
  final Map<String, int> variables = {};

  Uint8List block(int index) {
    final (offset, length) = blocks[index];
    return Uint8List.sublistView(bytes, offset, offset + length);
  }

  Uint8List variable(String name) => block(variables[name]!);

  List<(Uint8List, Uint8List)> tree(String name) => [
    for (final (key, value) in _treeEntries(name, inline: false))
      (block(key), block(value)),
  ];

  /// Entries of the inline-key tree [name] (`BITMAPKEYS`).
  List<(int, Uint8List)> inlineTree(String name) => [
    for (final (key, value) in _treeEntries(name, inline: true))
      (key, block(value)),
  ];

  /// `(key, value block)` of every leaf entry, walking branch pages and
  /// checking the leaf chain.
  List<(int, int)> _treeEntries(String name, {required bool inline}) {
    final tree = ByteData.sublistView(variable(name));
    expect(tree.getUint32(0), 0x74726565);
    expect(tree.getUint8(20), inline ? 1 : 0);
    final out = <(int, int)>[];
    final leaves = <int>[];
    void walk(int page) {
      final paths = ByteData.sublistView(block(page));
      final count = paths.getUint16(2);
      if (paths.getUint16(0) == 0) {
        for (var i = 0; i <= count; i++) {
          walk(paths.getUint32(12 + i * 8));
        }
        return;
      }
      expect(paths.getUint32(8), leaves.lastOrNull ?? 0, reason: 'backward');
      leaves.add(page);
      for (var i = 0; i < count; i++) {
        out.add((paths.getUint32(16 + i * 8), paths.getUint32(12 + i * 8)));
      }
    }

    walk(tree.getUint32(8));
    for (final (i, leaf) in leaves.indexed) {
      final forward = ByteData.sublistView(block(leaf)).getUint32(4);
      expect(forward, i + 1 < leaves.length ? leaves[i + 1] : 0);
    }
    expect(tree.getUint32(16), out.length);
    final format = variables.containsKey('KEYFORMAT')
        ? variable('KEYFORMAT')
        : null;
    if (format != null) {
      _keyFormat = [
        for (var i = 0; i < _u32(format, 8); i++) _u32(format, 12 + i * 4),
      ];
    }
    return out;
  }
}

/// Key format of the last car whose tree was read.
List<int> _keyFormat = const [];

int _u16(Uint8List b, int o) =>
    ByteData.sublistView(b).getUint16(o, Endian.little);
int _u32(Uint8List b, int o) =>
    ByteData.sublistView(b).getUint32(o, Endian.little);

/// Value of rendition key [attribute] (0 when the key format omits it).
int _token(Uint8List key, int attribute) {
  final position = _keyFormat.indexOf(attribute);
  return position < 0 ? 0 : _u16(key, position * 2);
}

const _scalePos = 12;
const _idiomPos = 15;
const _appearancePos = 7;
const _dimension2Pos = 9;
const _identifierPos = 17;
const _subtypePos = 16;
const _partPos = 2;

/// `(point size, icon index)` pairs of a multi-sized image rendition.
List<(int, int)> _sizes(Uint8List csi) {
  final sism = csi.sublist(184 + _u32(csi, 168));
  return [
    for (var i = 0; i < _u32(sism, 8); i++)
      (_u32(sism, 12 + i * 12), _u16(sism, 20 + i * 12)),
  ];
}

/// `(MLEC flags, decoded BGRA)` of an LZFSE bitmap rendition, checking the
/// `KCBC` chunk layout actool uses.
(int, Uint8List) _pixels(Uint8List csi) {
  final payload = csi.sublist(184 + _u32(csi, 168));
  expect(String.fromCharCodes(payload, 0, 4), 'MLEC');
  expect(_u32(payload, 8), 4, reason: 'lzfse');
  final out = BytesBuilder();
  var p = 16;
  for (var i = 0; i < _u32(payload, 12); i++) {
    expect(String.fromCharCodes(payload, p, p + 4), 'KCBC');
    final length = _u32(payload, p + 16);
    out.add(LzfseTestDecoder.decode(payload.sublist(p + 20, p + 20 + length)));
    p += 20 + length;
  }
  expect(p, payload.length);
  return (_u32(payload, 4), out.toBytes());
}

Uint8List _png(int width, int height, List<int> rgba) {
  final image = img.Image(width: width, height: height, numChannels: 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgba(x, y, rgba[0], rgba[1], rgba[2], rgba[3]);
    }
  }
  return img.encodePng(image);
}

void main() {
  final files = {
    '/c/Launch.imageset/a.png': _png(40, 20, [255, 0, 0, 255]),
    '/c/Launch.imageset/b.png': _png(80, 40, [0, 0, 255, 128]),
    '/c/AppIcon.appiconset/icon.png': _png(16, 16, [0, 200, 0, 255]),
    '/c/bad.png': Uint8List.fromList([1, 2, 3]),
  };
  Uint8List read(String path) => files[path]!;

  const catalog = AssetCatalog(
    path: '/c',
    imageSets: [
      ImageSetAsset(
        name: 'Launch',
        images: [
          ImageSetEntry(filePath: '/c/Launch.imageset/a.png'),
          ImageSetEntry(
            filePath: '/c/Launch.imageset/b.png',
            scale: 2,
            appearance: AssetAppearance.dark,
          ),
        ],
      ),
    ],
    colorSets: [
      ColorSetAsset(
        name: 'Background',
        colors: [
          ColorSetEntry(color: AssetColor(red: 0.2, green: 0.4, blue: 0.6)),
          ColorSetEntry(color: AssetColor.gray(0.5), idiom: AssetIdiom.ipad),
        ],
      ),
    ],
    appIconSets: [
      AppIconSetAsset(
        name: 'AppIcon',
        images: [
          AppIconEntry(
            filePath: '/c/AppIcon.appiconset/icon.png',
            size: 16,
            platform: 'ios',
          ),
        ],
      ),
    ],
  );

  Uint8List write({String? appIconName = 'AppIcon'}) =>
      const AssetsCarWriter().write(
        catalog,
        readFile: read,
        deploymentTarget: '15.0',
        appIconName: appIconName,
      );

  test('writes a BOM store with the CoreUI variables', () {
    final bom = BomTestReader(write());
    expect(bom.variables.keys, [
      'CARHEADER',
      'RENDITIONS',
      'FACETKEYS',
      'APPEARANCEKEYS',
      'KEYFORMAT',
      'EXTENDED_METADATA',
      'BITMAPKEYS',
    ]);
    final header = bom.variable('CARHEADER');
    expect(String.fromCharCodes(header, 0, 4), 'RATC');
    expect(_u32(header, 4), 975);
    expect(_u32(header, 16), bom.tree('RENDITIONS').length);
    final keyFormat = bom.variable('KEYFORMAT');
    expect(String.fromCharCodes(keyFormat, 0, 4), 'tmfk');
    expect(_keyFormat, [7, 13, 12, 15, 16, 9, 17, 1, 2]);
    final meta = bom.variable('EXTENDED_METADATA');
    expect(String.fromCharCodes(meta, 260, 264), '15.0');
    expect(String.fromCharCodes(meta, 516, 519), 'ios');
    expect(
      String.fromCharCodes(meta, 772, 772 + 82),
      '@(#)PROGRAM:CoreThemeDefinition  PROJECT:CoreThemeDefinition-653.4  '
      '[IIO-2784.5.4]',
    );
  });

  test('omits key format attributes no rendition uses', () {
    final bom = BomTestReader(write(appIconName: null));
    for (final (key, _) in bom.tree('RENDITIONS')) {
      expect(key.length, 16);
    }
    expect(_keyFormat, [7, 13, 12, 15, 16, 17, 1, 2]);
  });

  test('uses actool facet identifiers and writes BITMAPKEYS per facet', () {
    final bom = BomTestReader(write());
    final renditions = bom.tree('RENDITIONS');
    final facets = {
      for (final (key, value) in bom.tree('FACETKEYS'))
        String.fromCharCodes(key): _u16(value, 16),
    };
    // AppIcon's id from actool (Xcode 26.6) for the same name.
    expect(facets['AppIcon'], 6849);
    expect({
      for (final (k, _) in renditions) _token(k, _identifierPos),
    }, facets.values.toSet());
    final bitmaps = bom.inlineTree('BITMAPKEYS');
    expect([for (final (id, _) in bitmaps) id], facets.values.toList()..sort());
    final launch = bitmaps.firstWhere((b) => b.$1 == facets['Launch']).$2;
    // [1, 0, 4 + 4n, n] then per attribute masks in KEYFORMAT order.
    expect(
      [for (var i = 0; i < launch.length ~/ 4; i++) _u32(launch, i * 4)],
      [
        1,
        0,
        40,
        9,
        0xFFFFFFFF,
        1,
        6,
        1,
        1,
        1,
        0xFFFFFFFF,
        0xFFFFFFFF,
        0xFFFFFFFF,
      ],
    );
  });

  test('skips empty sets like actool', () {
    // actool (Xcode 26.6) compiles no facet for a set without images.
    final bom = BomTestReader(
      const AssetsCarWriter().write(
        AssetCatalog(
          path: '/c',
          imageSets: [
            ...catalog.imageSets,
            const ImageSetAsset(name: 'Empty', images: []),
          ],
          colorSets: [
            ...catalog.colorSets,
            const ColorSetAsset(name: 'NoColor', colors: []),
          ],
          appIconSets: [
            ...catalog.appIconSets,
            const AppIconSetAsset(name: 'EmptyIcon', images: []),
          ],
        ),
        readFile: read,
        deploymentTarget: '15.0',
        appIconName: 'AppIcon',
        alternateAppIconNames: const ['EmptyIcon'],
      ),
    );
    expect(
      [for (final (k, _) in bom.tree('FACETKEYS')) String.fromCharCodes(k)],
      ['AppIcon', 'Background', 'Launch'],
    );
    expect(bom.inlineTree('BITMAPKEYS'), hasLength(3));
  });

  test('merges an image set and a color set of the same name like actool', () {
    // actool keeps both renditions under one image facet, without a notice.
    final bom = BomTestReader(
      const AssetsCarWriter().write(
        AssetCatalog(
          path: '/c',
          imageSets: catalog.imageSets,
          colorSets: [
            ColorSetAsset(name: 'Launch', colors: catalog.colorSets[0].colors),
          ],
        ),
        readFile: read,
        deploymentTarget: '15.0',
      ),
    );
    final facets = bom.tree('FACETKEYS');
    expect(facets, hasLength(1));
    expect(_u16(facets.single.$2, 12), 181);
    expect(bom.tree('RENDITIONS'), hasLength(4));
  });

  test('writes 29-byte tree headers', () {
    final bom = BomTestReader(write());
    List<int> tail(String name) => bom.variable(name).sublist(20);
    for (final name in ['RENDITIONS', 'FACETKEYS', 'APPEARANCEKEYS']) {
      expect(tail(name), List.filled(9, 0), reason: name);
    }
    expect(tail('BITMAPKEYS'), [1, 0, 0, 0, 0, 0, 0, 0, 0]);
  });

  test('keeps large catalogs readable through branch pages', () {
    final images = [
      for (var i = 0; i < 200; i++)
        ImageSetAsset(
          name: 'img$i',
          images: [
            for (final scale in [1, 2, 3])
              ImageSetEntry(filePath: '/c/Launch.imageset/a.png', scale: scale),
          ],
        ),
    ];
    final bom = BomTestReader(
      const AssetsCarWriter().write(
        AssetCatalog(path: '/c', imageSets: images),
        readFile: read,
        deploymentTarget: '15.0',
      ),
    );
    expect(bom.tree('RENDITIONS'), hasLength(600));
    expect(bom.tree('FACETKEYS'), hasLength(200));
    final ids = [for (final (id, _) in bom.inlineTree('BITMAPKEYS')) id];
    expect(ids, hasLength(200));
    expect(ids, [...ids]..sort());
  });

  test('is deterministic', () {
    expect(write(), write());
  });

  test('names every asset in FACETKEYS with its identifier', () {
    final bom = BomTestReader(write());
    final facets = {
      for (final (key, value) in bom.tree('FACETKEYS'))
        String.fromCharCodes(key): value,
    };
    expect(facets.keys, ['AppIcon', 'Background', 'Launch']);
    expect(_u16(facets['Background']!, 12), 217);
    expect(_u16(facets['Launch']!, 12), 181);
    expect(_u16(facets['AppIcon']!, 12), 220);

    final appearances = {
      for (final (key, value) in bom.tree('APPEARANCEKEYS'))
        String.fromCharCodes(key): _u16(value, 0),
    };
    expect(appearances, {'UIAppearanceAny': 0, 'UIAppearanceDark': 1});
  });

  test('encodes renditions in sorted key order with CSI headers', () {
    final bom = BomTestReader(write());
    final renditions = bom.tree('RENDITIONS');
    final keys = [for (final (key, _) in renditions) key];
    for (var i = 1; i < keys.length; i++) {
      expect(_compare(keys[i - 1], keys[i]), lessThan(0));
    }
    for (final (_, csi) in renditions) {
      expect(String.fromCharCodes(csi, 0, 4), 'ISTC');
    }

    final colors = [
      for (final (key, csi) in renditions)
        if (_token(key, _partPos) == 217) (key, csi),
    ];
    expect(colors, hasLength(2));
    final (srgbKey, srgb) = colors.firstWhere(
      (c) => _token(c.$1, _idiomPos) == 0,
    );
    expect(_u16(srgb, 36), 1009);
    expect(String.fromCharCodes(srgb, 40, 50), 'Background');
    final payload = srgb.sublist(184 + _u32(srgb, 168));
    expect(String.fromCharCodes(payload, 0, 4), 'RLOC');
    expect(_u32(payload, 8), 1, reason: 'sRGB');
    final components = ByteData.sublistView(payload, 16);
    expect(components.getFloat64(0, Endian.little), 0.2);
    expect(components.getFloat64(24, Endian.little), 1.0);
    expect(_token(srgbKey, _scalePos), 1);
    final gray = colors.firstWhere((c) => _token(c.$1, _idiomPos) == 2).$2;
    expect(_u32(gray.sublist(184 + _u32(gray, 168)), 8), 2);
  });

  test('stores image set bitmaps as premultiplied BGRA', () {
    final renditions = BomTestReader(write()).tree('RENDITIONS');
    final images = [
      for (final (key, csi) in renditions)
        if (_token(key, _partPos) == 181) (key, csi),
    ];
    expect(images, hasLength(2));
    final (key1, one) = images.firstWhere((i) => _token(i.$1, _scalePos) == 1);
    expect(_token(key1, _appearancePos), 0);
    expect(_u32(one, 12), 40);
    expect(_u32(one, 16), 20);
    expect(_u32(one, 20), 100);
    expect(String.fromCharCodes(one, 24, 28), 'BGRA');
    expect(_u16(one, 36), 12);
    final (flags, pixels) = _pixels(one);
    expect(flags, 3, reason: 'opaque');
    expect(pixels, hasLength(40 * 20 * 4));
    expect(pixels.sublist(0, 4), [0, 0, 255, 255]);

    final (key2, two) = images.firstWhere((i) => _token(i.$1, _scalePos) == 2);
    expect(_token(key2, _appearancePos), 1);
    expect(_u32(two, 20), 200);
    final (flags2, pixels2) = _pixels(two);
    expect(flags2, 1);
    expect(pixels2.sublist(0, 4), [128, 0, 0, 128]);
  });

  test('writes the app icon for iPhone and iPad plus a size index', () {
    final renditions = BomTestReader(write()).tree('RENDITIONS');
    final icons = [
      for (final (key, csi) in renditions)
        if (_token(key, _partPos) == 220) (key, csi),
    ];
    expect([for (final (k, _) in icons) _token(k, _idiomPos)], [1, 2]);
    expect([for (final (k, _) in icons) _token(k, _dimension2Pos)], [1, 1]);
    final index = [
      for (final (key, csi) in renditions)
        if (_token(key, _partPos) == 218) csi,
    ];
    expect(index, hasLength(2));
    final sism = index.first.sublist(184 + _u32(index.first, 168));
    expect(String.fromCharCodes(sism, 0, 4), 'SISM');
    expect(_u32(sism, 12), 16);
    final ids = {for (final (k, _) in icons) _token(k, _identifierPos)};
    expect(ids, hasLength(1));
  });

  test('lays out a legacy icon set like actool', () {
    const slots = [
      (AssetIdiom.iphone, 20.0, 2),
      (AssetIdiom.iphone, 60.0, 2),
      (AssetIdiom.iphone, 60.0, 3),
      (AssetIdiom.ipad, 76.0, 2),
      (AssetIdiom.ipad, 83.5, 2),
      (AssetIdiom.iosMarketing, 1024.0, 1),
    ];
    final legacyFiles = <String, Uint8List>{
      for (final (idiom, size, scale) in slots)
        '/l/${idiom.json}-$size@$scale.png': _png(
          (size * scale).round(),
          (size * scale).round(),
          [0, 0, 0, 255],
        ),
    };
    final car = const AssetsCarWriter().write(
      AssetCatalog(
        path: '/l',
        appIconSets: [
          AppIconSetAsset(
            name: 'AppIcon',
            images: [
              for (final (idiom, size, scale) in slots)
                AppIconEntry(
                  filePath: '/l/${idiom.json}-$size@$scale.png',
                  size: size,
                  scale: scale,
                  idiom: idiom,
                ),
            ],
          ),
        ],
      ),
      readFile: (path) => legacyFiles[path]!,
      deploymentTarget: '13.0',
      appIconName: 'AppIcon',
    );
    final renditions = BomTestReader(car).tree('RENDITIONS');
    for (final (key, csi) in renditions) {
      if (_token(key, _partPos) == 220) {
        expect(_u32(csi, 20), _token(key, _scalePos) * 100);
      }
    }
    // (idiom, scale, subtype, icon index, pixel width)
    final icons = {
      for (final (key, csi) in renditions)
        if (_token(key, _partPos) == 220)
          (
            _token(key, _idiomPos),
            _token(key, _scalePos),
            _token(key, _subtypePos),
            _token(key, _dimension2Pos),
            _u32(csi, 12),
          ),
    };
    // Point sizes ranked: 20, 60, 76, 83.5, 90 (synthesized), 1024.
    expect(icons, {
      (1, 2, 0, 1, 40),
      (1, 2, 0, 2, 120),
      (1, 3, 0, 2, 180),
      (2, 2, 0, 3, 152),
      (2, 2, 0, 4, 167),
      (6, 1, 0, 6, 1024),
      (1, 2, 1792, 5, 180),
    });
    final multiSized = {
      for (final (key, csi) in renditions)
        if (_token(key, _partPos) == 218)
          (_token(key, _idiomPos), _token(key, _subtypePos)): _sizes(csi),
    };
    expect(multiSized, {
      (1, 0): [(20, 1), (60, 2)],
      (1, 1792): [(90, 5)],
      (2, 0): [(76, 3), (83, 4)],
      (6, 0): [(1024, 6)],
    });
  });

  test('writes single-size appearances, iPad only when targeted, and '
      'alternate icons', () {
    final single = <String, Uint8List>{
      for (final name in ['any', 'dark', 'tinted', 'red'])
        '/s/$name.png': _png(4, 4, [9, 9, 9, 255]),
    };
    AppIconSetAsset set(String name, List<(String, AssetAppearance)> files) =>
        AppIconSetAsset(
          name: name,
          images: [
            for (final (file, appearance) in files)
              AppIconEntry(
                filePath: '/s/$file.png',
                size: 1024,
                platform: 'ios',
                appearance: appearance,
              ),
          ],
        );
    final catalog = AssetCatalog(
      path: '/s',
      appIconSets: [
        set('AppIcon', [
          ('any', AssetAppearance.any),
          ('dark', AssetAppearance.dark),
          ('tinted', AssetAppearance.tinted),
        ]),
        set('AppIconRed', [('red', AssetAppearance.any)]),
        set('Unused', [('red', AssetAppearance.any)]),
      ],
    );
    Uint8List build(Set<AssetIdiom> devices) => const AssetsCarWriter().write(
      catalog,
      readFile: (path) => single[path]!,
      deploymentTarget: '16.4',
      appIconName: 'AppIcon',
      alternateAppIconNames: ['AppIconRed'],
      targetDevices: devices,
    );

    final both = BomTestReader(build({AssetIdiom.iphone, AssetIdiom.ipad}));
    expect(
      String.fromCharCodes(both.variable('EXTENDED_METADATA'), 260, 264),
      '16.4',
    );
    final facets = [
      for (final (key, _) in both.tree('FACETKEYS')) String.fromCharCodes(key),
    ];
    expect(facets, ['AppIcon', 'AppIconRed']);
    expect(
      {
        for (final (key, value) in both.tree('APPEARANCEKEYS'))
          String.fromCharCodes(key): _u16(value, 0),
      },
      {'ISAppearanceTintable': 10, 'UIAppearanceAny': 0, 'UIAppearanceDark': 1},
    );
    final icons = {
      for (final (key, _) in both.tree('RENDITIONS'))
        if (_token(key, _partPos) == 220)
          (
            _token(key, _identifierPos),
            _token(key, _idiomPos),
            _token(key, _appearancePos),
            _token(key, _dimension2Pos),
          ),
    };
    expect(icons, hasLength(8));
    expect(icons.map((i) => i.$3).toSet(), {0, 1, 10});
    expect(icons.map((i) => i.$4).toSet(), {1});

    final phoneOnly = BomTestReader(build({AssetIdiom.iphone}));
    expect(
      phoneOnly.tree('RENDITIONS').where((r) => _token(r.$1, _idiomPos) == 2),
      isEmpty,
    );
  });

  test('omits the app icon unless it is requested', () {
    final renditions = BomTestReader(
      write(appIconName: null),
    ).tree('RENDITIONS');
    expect(
      renditions.where((r) => {218, 220}.contains(_token(r.$1, _partPos))),
      isEmpty,
    );
  });

  test('rejects undecodable images', () {
    expect(
      () => const AssetsCarWriter().write(
        const AssetCatalog(
          path: '/c',
          imageSets: [
            ImageSetAsset(
              name: 'Bad',
              images: [ImageSetEntry(filePath: '/c/bad.png')],
            ),
          ],
        ),
        readFile: read,
        deploymentTarget: '15.0',
      ),
      throwsA(isA<AssetsCarException>()),
    );
  });

  test('skips undecodable image sets when asked', () {
    final skipped = <String>[];
    final car =
        AssetsCarWriter(
          parseVector: (_, path, _) =>
              throw FormatException('$path: SVG has no root element'),
        ).write(
          const AssetCatalog(
            path: '/c',
            imageSets: [
              ImageSetAsset(
                name: 'Bad',
                images: [ImageSetEntry(filePath: '/c/bad.svg')],
              ),
            ],
          ),
          readFile: (_) => Uint8List(0),
          deploymentTarget: '15.0',
          onSkipped: (name, reason) => skipped.add('$name $reason'),
        );
    expect(skipped, [contains('Bad /c/bad.svg: SVG')]);
    expect(BomTestReader(car).tree('FACETKEYS'), isEmpty);
  });

  const svgIconCatalog = AssetCatalog(
    path: '/c',
    imageSets: [
      ImageSetAsset(
        name: 'Launch',
        images: [ImageSetEntry(filePath: '/c/Launch.imageset/a.png')],
      ),
    ],
    colorSets: [
      ColorSetAsset(
        name: 'Background',
        colors: [ColorSetEntry(color: AssetColor.gray(0.5))],
      ),
    ],
    appIconSets: [
      AppIconSetAsset(
        name: 'AppIcon',
        images: [
          AppIconEntry(
            filePath: '/c/AppIcon.appiconset/icon.svg',
            size: 60,
            platform: 'ios',
          ),
        ],
      ),
    ],
  );

  test('skips an undecodable app icon and writes the rest', () {
    final skipped = <String>[];
    final car = const AssetsCarWriter().write(
      svgIconCatalog,
      readFile: (path) => files[path] ?? Uint8List.fromList('<svg/>'.codeUnits),
      deploymentTarget: '15.0',
      appIconName: 'AppIcon',
      onSkipped: (name, reason) => skipped.add(name),
    );
    expect(skipped, ['AppIcon']);
    final names = BomTestReader(car).tree('FACETKEYS').map((e) => e.$1);
    final text = String.fromCharCodes(names.expand((b) => b));
    expect(text, contains('Launch'));
    expect(text, contains('Background'));
    expect(text, isNot(contains('AppIcon')));
  });

  test('names the undecodable app icon when not skipping', () {
    expect(
      () => const AssetsCarWriter().write(
        svgIconCatalog,
        readFile: (path) =>
            files[path] ?? Uint8List.fromList('<svg/>'.codeUnits),
        deploymentTarget: '15.0',
        appIconName: 'AppIcon',
      ),
      throwsA(
        isA<AssetsCarException>().having(
          (e) => e.message,
          'message',
          startsWith('asset AppIcon:'),
        ),
      ),
    );
  });

  group('vector and HEIF image sets', () {
    List<(Uint8List, Uint8List)> images(Uint8List car) => [
      for (final (key, csi) in BomTestReader(car).tree('RENDITIONS'))
        if (_token(key, _partPos) == 181 && _u16(csi, 36) != 9) (key, csi),
    ];
    List<(Uint8List, Uint8List)> vectors(Uint8List car) => [
      for (final (key, csi) in BomTestReader(car).tree('RENDITIONS'))
        if (_u16(csi, 36) == 9) (key, csi),
    ];

    test('a single-scale vector expands to 1x, 2x and 3x like actool', () {
      final warnings = <String>[];
      final rasterized = <double>[];
      final car =
          AssetsCarWriter(
            parseVector: (bytes, path, warn) {
              warn('$path: <text> is not supported, it is left out');
              return FakeVector(10, 20, rasterized);
            },
          ).write(
            const AssetCatalog(
              path: '/c',
              imageSets: [
                ImageSetAsset(
                  name: 'V',
                  images: [
                    ImageSetEntry(filePath: '/c/v.svg', singleScale: true),
                  ],
                ),
              ],
            ),
            readFile: (_) => Uint8List.fromList('<svg/>'.codeUnits),
            deploymentTarget: '15.0',
            onWarning: warnings.add,
          );
      final out = images(car);
      expect(out, hasLength(3));
      for (final (key, csi) in out) {
        final scale = _token(key, _scalePos);
        expect(_u32(csi, 12), 10 * scale, reason: 'width @${scale}x');
        expect(_u32(csi, 16), 20 * scale);
        expect(_u32(csi, 20), scale * 100);
      }
      expect(rasterized, [1, 2, 3]);
      expect(warnings, ['/c/v.svg: <text> is not supported, it is left out']);
    });

    test('explicit scales win over the single-scale expansion', () {
      final car =
          AssetsCarWriter(parseVector: (_, _, _) => FakeVector(4, 4, [])).write(
            const AssetCatalog(
              path: '/c',
              imageSets: [
                ImageSetAsset(
                  name: 'V',
                  images: [
                    ImageSetEntry(filePath: '/c/v.pdf', singleScale: true),
                    ImageSetEntry(filePath: '/c/v@2x.pdf', scale: 2),
                  ],
                ),
              ],
            ),
            readFile: (_) => Uint8List.fromList('%PDF-1.4'.codeUnits),
            deploymentTarget: '15.0',
          );
      expect([for (final (k, _) in images(car)) _token(k, _scalePos)]..sort(), [
        1,
        2,
        3,
      ]);
    });

    test('a vector at an explicit scale expands like actool', () {
      final rasterized = <double>[];
      AssetsCarWriter(
        parseVector: (_, _, _) => FakeVector(4, 4, rasterized),
      ).write(
        const AssetCatalog(
          path: '/c',
          imageSets: [
            ImageSetAsset(
              name: 'V',
              images: [ImageSetEntry(filePath: '/c/v.svg', scale: 3)],
            ),
          ],
        ),
        readFile: (_) => Uint8List(0),
        deploymentTarget: '15.0',
      );
      expect(rasterized, [3, 1, 2]);
    });

    test('a single-scale bitmap stays a single 1x rendition', () {
      final car = const AssetsCarWriter().write(
        const AssetCatalog(
          path: '/c',
          imageSets: [
            ImageSetAsset(
              name: 'P',
              images: [ImageSetEntry(filePath: '/c/p.png', singleScale: true)],
            ),
          ],
        ),
        readFile: (_) => img.encodePng(img.Image(width: 2, height: 2)),
        deploymentTarget: '15.0',
      );
      expect(images(car), hasLength(1));
    });

    test('stores the SVG document like actool', () {
      final svg = Uint8List.fromList(_actoolSvg.codeUnits);
      final car =
          AssetsCarWriter(
            parseVector: (_, _, _) => FakeVector(10, 20, []),
          ).write(
            const AssetCatalog(
              path: '/c',
              imageSets: [
                ImageSetAsset(
                  name: 'V',
                  images: [
                    ImageSetEntry(filePath: '/c/v.svg', singleScale: true),
                  ],
                ),
              ],
            ),
            readFile: (_) => svg,
            deploymentTarget: '15.0',
          );
      final [(key, csi)] = vectors(car);
      expect(_token(key, _scalePos), 0);
      expect(_token(key, _partPos), 181);
      // Recorded from actool (Xcode 26) for the same document.
      expect(_hex(csi), _actoolSvgCsi);
      for (final (_, bitmap) in images(car)) {
        expect(_u32(bitmap, 8), 0x14, reason: 'vector-based, automatic');
      }
    });

    test('preserved vector data and template intent set actool flags', () {
      final car =
          AssetsCarWriter(parseVector: (_, _, _) => FakeVector(4, 4, [])).write(
            const AssetCatalog(
              path: '/c',
              imageSets: [
                ImageSetAsset(
                  name: 'P',
                  preservesVectorRepresentation: true,
                  images: [
                    ImageSetEntry(filePath: '/c/p.pdf', singleScale: true),
                  ],
                ),
                ImageSetAsset(
                  name: 'T',
                  templateRenderingIntent: TemplateRenderingIntent.template,
                  images: [
                    ImageSetEntry(filePath: '/c/t.svg', singleScale: true),
                  ],
                ),
                ImageSetAsset(
                  name: 'O',
                  templateRenderingIntent: TemplateRenderingIntent.original,
                  images: [ImageSetEntry(filePath: '/c/o.png', scale: 2)],
                ),
              ],
            ),
            readFile: (path) => path.endsWith('.png')
                ? img.encodePng(img.Image(width: 2, height: 2))
                : Uint8List.fromList('%PDF-1.4'.codeUnits),
            deploymentTarget: '15.0',
          );
      final pdf = [
        for (final v in vectors(car))
          if (_token(v.$1, _partPos) == 42) v,
      ];
      expect(pdf, hasLength(1));
      expect(_token(pdf.single.$1, _scalePos), 1);
      expect(String.fromCharCodes(pdf.single.$2, 24, 28), ' FDP');
      // P: 0x114 (vector, automatic, preserved), T: 0x0c (vector,
      // template), O: 0x00 (bitmap, original).
      expect(
        {for (final (_, csi) in images(car)) _u32(csi, 8)},
        {0x114, 0x0c, 0x00},
      );
    });
  });
}

int _compare(Uint8List a, Uint8List b) {
  for (var i = 0; i < a.length && i < b.length; i++) {
    if (a[i] != b[i]) return a[i] - b[i];
  }
  return a.length - b.length;
}

/// A [VectorImage] of a fixed size recording each rasterization scale.
@internal
final class FakeVector implements VectorImage {
  FakeVector(this.width, this.height, this.log);

  @override
  final double width;
  @override
  final double height;
  final List<double> log;

  @override
  BitmapSource rasterize(double scale) {
    log.add(scale);
    final w = (width * scale).round();
    final h = (height * scale).round();
    return BitmapSource(
      width: w,
      height: h,
      opaque: true,
      bgra: Uint8List(w * h * 4)..fillRange(0, w * h * 4, 255),
    );
  }
}

String _hex(Uint8List bytes) =>
    [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();

const _actoolSvg =
    // ignore: missing_whitespace_between_adjacent_strings
    '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="20">'
    '<rect width="10" height="20" fill="red"/></svg>\n';

/// The CSI `actool` writes for [_actoolSvg] stored as `v.svg`.
const _actoolSvgCsi =
    '4953544301000000040000000000000000000000000000002047565300000000'
    '0000000009000000762e73766700000000000000000000000000000000000000'
    '0000000000000000000000000000000000000000000000000000000000000000'
    '0000000000000000000000000000000000000000000000000000000000000000'
    '0000000000000000000000000000000000000000000000000000000000000000'
    '00000000000000001c00000001000000000000007b000000ec03000008000000'
    '000000000000803fee030000040000000100000044574152000000006f000000'
    '3c73766720786d6c6e733d22687474703a2f2f7777772e77332e6f72672f3230'
    '30302f737667222077696474683d22313022206865696768743d223230223e3c'
    '726563742077696474683d22313022206865696768743d223230222066696c6c'
    '3d22726564222f3e3c2f7376673e0a';
