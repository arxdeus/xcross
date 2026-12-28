// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog_reader.dart';
import 'package:xcross/src/shared/apple/asset_catalog/assets_car_writer.dart';

import '../../support/native_test_file_system.dart';

const _slots = [
  ('iphone', '20', 2), ('iphone', '20', 3), //
  ('iphone', '29', 1), ('iphone', '29', 2), ('iphone', '29', 3),
  ('iphone', '40', 2), ('iphone', '40', 3),
  ('iphone', '60', 2), ('iphone', '60', 3),
  ('ipad', '20', 1), ('ipad', '20', 2),
  ('ipad', '29', 1), ('ipad', '29', 2),
  ('ipad', '40', 1), ('ipad', '40', 2),
  ('ipad', '76', 1), ('ipad', '76', 2),
  ('ipad', '83.5', 2), ('ios-marketing', '1024', 1),
];

/// Whole `Assets.car` files hashed as `xcrun actool` (Xcode 26.6) writes them
/// for the same catalogs.
///
/// Set XCROSS_ACTOOL_GOLDEN=1 on macOS to compare with the installed actool.
void main() {
  final cases = <String, (String, img.Color Function(int x, int y, int size))>{
    'color': (
      'dfca33158bc3bedd10983b02dda8563d09e8c26733f9c6659bda4bcef8e5a75f',
      (x, y, size) => img.ColorRgba8(x * 5 & 255, y * 3 & 255, size & 255, 255),
    ),
    'gray': (
      '33a08f777e0588daae7161e7116b3431e8d844111b261b49cfe2fe8bfd348305',
      (x, y, size) {
        final v = (x ~/ 5 * 9 + y ~/ 4) & 255;
        return img.ColorRgba8(v, v, v, 255);
      },
    ),
    'mixed': (
      '9c7f8c53a956f15e392c511a80277d98f27fa533b3b177c03badf05bb206be85',
      (x, y, size) {
        final v = (x ~/ 7 * 40 + y) & 255;
        return img.ColorRgba8(v, size % 3 == 0 ? v : y & 255, v, 255);
      },
    ),
  };
  for (final MapEntry(key: name, value: (hash, pixel)) in cases.entries) {
    test('$name icon set matches actool byte for byte', () {
      final dir = Directory.systemTemp.createTempSync('car_golden');
      addTearDown(() => dir.deleteSync(recursive: true));
      final catalog = p.join(dir.path, 'Assets.xcassets');
      final set = p.join(catalog, 'AppIcon.appiconset');
      Directory(set).createSync(recursive: true);
      final images = <Map<String, String>>[];
      for (final (idiom, points, scale) in _slots) {
        final size = (double.parse(points) * scale).round();
        final file = '$idiom-$points@${scale}x.png';
        final image = img.Image(width: size, height: size, numChannels: 4);
        for (final pix in image) {
          image.setPixel(pix.x, pix.y, pixel(pix.x, pix.y, size));
        }
        File(p.join(set, file)).writeAsBytesSync(img.encodePng(image));
        images.add({
          'idiom': idiom,
          'size': '${points}x$points',
          'scale': '${scale}x',
          'filename': file,
        });
      }
      File(p.join(set, 'Contents.json')).writeAsStringSync(
        jsonEncode({
          'images': images,
          'info': {'version': 1, 'author': 'xcode'},
        }),
      );
      final result = AssetCatalogReader(
        const NativeTestFileSystem(),
        p.context,
      ).read(catalog);
      final car = const AssetsCarWriter().write(
        result.catalog,
        readFile: (path) => File(path).readAsBytesSync(),
        deploymentTarget: '13.0',
        appIconName: 'AppIcon',
      );
      if (Platform.environment['XCROSS_ACTOOL_GOLDEN'] == '1') {
        final run = Process.runSync('xcrun', [
          'actool', catalog, '--compile', dir.path, //
          '--platform', 'iphoneos', '--minimum-deployment-target', '13.0',
          '--app-icon', 'AppIcon',
          '--target-device', 'iphone', '--target-device', 'ipad',
          '--output-partial-info-plist', p.join(dir.path, 'info.plist'),
        ]);
        expect(run.exitCode, 0, reason: '${run.stdout}${run.stderr}');
        final actool = File(p.join(dir.path, 'Assets.car')).readAsBytesSync();
        expect('${sha256.convert(actool)}', hash, reason: 'actool');
      }
      expect('${sha256.convert(car)}', hash);
    });
  }
}
