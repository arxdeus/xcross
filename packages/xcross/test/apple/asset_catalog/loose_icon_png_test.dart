// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/app_icon_stager.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog_reader.dart';
import 'package:xcross/src/shared/apple/asset_catalog/loose_icon_png.dart';

import '../support/icon_samples.dart';
import '../support/native_test_file_system.dart';

/// Digests of the loose PNGs `xcrun actool` (Xcode 26.6) writes for the icons
/// of [IconSamples] at deployment target 10.3, which stages every slot. Each
/// covers one catalog: a `name sha256` line per file, sorted by name.
const _slots = {
  'opaque': 'f1921bc0e753b73712c51f266bd0af355f15ac9486efa7732baf8f7cd158adab',
  'translucent':
      '8ad5bf46d71cc80c97870c35828ce8a0cb73d9ac3e0feb8791be517ae048e96a',
  'noise': '8f86d872c1baa6da8ec3460f1df399046f154539e89c2e9e20f47887cd85b069',
  'gray': '29c967158bdf15fa5acd232065a2eb432b74f3efc5d32c523c2582f714000c77',
  'grayAlpha':
      'a2f44a9009226120613d4f10f4e310512c59cd7f8f7bf9f82884215e376b8fd5',
  'palette': '6fc1250d13972e43ab3972e83eab8fe672b10f923cb3e786079cfc4f70b7bec8',
  'bilevel': '2afeeefb9af975fb5d7465a03e54eeb0398f47a96cc78917bd22f643835825c9',
  'metadata':
      '82f87a4e155cc5afbbb25610d8937151de0ed0c0e6db6ee00e0b08f3eca2648c',
};

const _single = {
  'opaque': '17b8665b92bc28ba3523102aa6bb95aa29aa81978ef177cfdee8bea4a48e8052',
  'translucent':
      '54a490a825460afbf1c1fa533cd926efb978ada04bc30d62ce307171a72d9107',
  'noise': '13195a4501cc4db0d9781f925fedbecc01d91ebe4730c09b9cabbef7df1c7d9c',
  'gray': 'e5992f1b2545699b0f5518667c517c30b39e3f2e95cf371f653b581892665afa',
  'bilevel': '977479772d3bbe66de11b5105452610e39dd64ea06790b52b02eb57e2713741d',
};

void main() {
  late Directory tmp;
  const fs = NativeTestFileSystem();
  final paths = p.context;

  setUp(() => tmp = Directory.systemTemp.createTempSync('loose_icon'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<String> digest(
    List<Map<String, String>> images,
    Uint8List Function(String filename) source,
  ) async {
    final catalog = p.join(tmp.path, 'Assets.xcassets');
    final set = Directory(p.join(catalog, 'AppIcon.appiconset'))
      ..createSync(recursive: true);
    for (final image in images) {
      final name = image['filename']!;
      File(p.join(set.path, name)).writeAsBytesSync(source(name));
    }
    File(
      p.join(set.path, 'Contents.json'),
    ).writeAsStringSync(jsonEncode({'images': images}));
    final app = Directory(p.join(tmp.path, 'Runner.app'))..createSync();
    await AppIconStager(fs, paths).stage(
      AssetCatalogReader(
        fs,
        paths,
      ).read(catalog).catalog.appIconSet('AppIcon')!,
      bundleDir: app.path,
      deviceFamilies: {AssetIdiom.iphone, AssetIdiom.ipad},
      deploymentTarget: '10.3',
    );
    final lines = [
      for (final file in app.listSync().cast<File>())
        '${p.basename(file.path)} ${sha256.convert(file.readAsBytesSync())}\n',
    ]..sort();
    return '${sha256.convert(utf8.encode(lines.join()))}';
  }

  for (final MapEntry(key: kind, value: expected) in _slots.entries) {
    test('$kind icons, one file per slot, match actool', () async {
      final pixels = <String, int>{};
      final images = [
        for (final (idiom, size, scale) in IconSamples.slots)
          {
            'idiom': idiom,
            'size': size,
            'scale': '${scale}x',
            'filename': '$idiom-$size-$scale.png',
          },
      ];
      for (final (idiom, size, scale) in IconSamples.slots) {
        pixels['$idiom-$size-$scale.png'] =
            (double.parse(size.split('x').first) * scale).round();
      }
      expect(
        await digest(images, (name) => IconSamples.kinds[kind]!(pixels[name]!)),
        expected,
      );
    });
  }

  for (final MapEntry(key: kind, value: expected) in _single.entries) {
    test('$kind icons downscaled from 1024 px match actool', () async {
      const image = {
        'idiom': 'universal',
        'platform': 'ios',
        'size': '1024x1024',
        'filename': 'icon.png',
      };
      expect(
        await digest([image], (_) => IconSamples.kinds[kind]!(1024)),
        expected,
      );
    });
  }

  test('copies what actool does not repack', () {
    final deep = img.encodePng(
      img.Image(width: 70, height: 70, format: img.Format.uint16),
    );
    expect(LooseIconPng.pack(deep), same(deep));
    final packed = LooseIconPng.pack(IconSamples.kinds['opaque']!(70));
    expect(LooseIconPng.pack(packed), same(packed));
  });

  test('leaves damaged files alone', () {
    final png = IconSamples.kinds['opaque']!(70);
    for (final length in [0, 8, 20, 45, png.length ~/ 2, png.length - 6]) {
      final cut = Uint8List.sublistView(png, 0, length);
      expect(LooseIconPng.pack(cut), same(cut), reason: '$length bytes');
    }
    final flipped = Uint8List.fromList(png)..[png.length ~/ 2] ^= 0xff;
    expect(() => LooseIconPng.pack(flipped), returnsNormally);
  });
}
