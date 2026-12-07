// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

// Builds simulator icon check inputs (see simulator_icon_check.sh).
//
//   dart run tool/coreui_verify/xcross_bundle.dart fixture <dir.xcassets>
//   dart run tool/coreui_verify/xcross_bundle.dart stage <xcassets> <App.app>
//
// `fixture` writes a legacy Flutter AppIcon set whose slots each have a
// unique solid key color (listed in slots.json next to the catalog) inside a
// gradient frame, so a screenshot reveals which slot the Home Screen used.
// `stage` runs the xcross native pipeline like app_resource_compiler:
// AppIconStager (loose icons + CFBundleIcons) and AssetsCarWriter, writing
// Assets.car and icons into the bundle and the plist fragment to
// <App.app>/../icons.plist-fragment.
import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/asset_catalog/app_icon_stager.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog_reader.dart';
import 'package:xcross/src/shared/apple/asset_catalog/assets_car_writer.dart';

@internal
final class ToolFileSystem implements HostFileSystemInterface {
  const ToolFileSystem();
  @override
  File file(String path) => File(path);
  @override
  Directory directory(String path) => Directory(path);
  @override
  Link link(String path) => Link(path);
  @override
  void makeExecutable(String path) {}
  @override
  void setPermissions(String path, int mode) {}
  @override
  Future<void> createArchiveLink(String destination, String target) =>
      Link(destination).create(target);
}

/// (idiom, point size, scale, key color RGB).
const _slots = [
  ('iphone', '20', 2, [255, 0, 0]),
  ('iphone', '20', 3, [0, 255, 0]),
  ('iphone', '29', 1, [0, 0, 255]),
  ('iphone', '29', 2, [255, 255, 0]),
  ('iphone', '29', 3, [255, 0, 255]),
  ('iphone', '40', 2, [0, 255, 255]),
  ('iphone', '40', 3, [128, 0, 0]),
  ('iphone', '60', 2, [255, 128, 0]),
  ('iphone', '60', 3, [0, 128, 255]),
  ('ipad', '20', 1, [128, 128, 0]),
  ('ipad', '20', 2, [128, 0, 128]),
  ('ipad', '29', 1, [0, 128, 128]),
  ('ipad', '29', 2, [255, 128, 128]),
  ('ipad', '40', 1, [128, 255, 128]),
  ('ipad', '40', 2, [128, 128, 255]),
  ('ipad', '76', 1, [64, 0, 128]),
  ('ipad', '76', 2, [128, 255, 0]),
  ('ipad', '83.5', 2, [255, 0, 128]),
  ('ios-marketing', '1024', 1, [0, 64, 0]),
];

void _fixture(String root) {
  final dir = Directory(p.join(root, 'AppIcon.appiconset'))
    ..createSync(recursive: true);
  File(
    p.join(root, 'Contents.json'),
  ).writeAsStringSync('{"info":{"version":1,"author":"xcode"}}');
  final images = <Map<String, String>>[];
  final slots = <Map<String, Object>>[];
  for (final (idiom, size, scale, key) in _slots) {
    final px = (double.parse(size) * scale).round();
    final image = img.Image(width: px, height: px);
    final inset = px ~/ 6;
    for (var y = 0; y < px; y++) {
      for (var x = 0; x < px; x++) {
        final inside =
            x >= inset && y >= inset && x < px - inset && y < px - inset;
        if (inside) {
          image.setPixelRgb(x, y, key[0], key[1], key[2]);
        } else {
          image.setPixelRgb(x, y, x * 255 ~/ px, y * 255 ~/ px, 160);
        }
      }
    }
    final name = 'Icon-$idiom-${size}x$size@${scale}x.png';
    File(p.join(dir.path, name)).writeAsBytesSync(img.encodePng(image));
    images.add({
      'idiom': idiom,
      'size': '${size}x$size',
      'scale': '${scale}x',
      'filename': name,
    });
    slots.add({'slot': '$idiom $size@${scale}x', 'rgb': key, 'px': px});
  }
  File(p.join(dir.path, 'Contents.json')).writeAsStringSync(
    jsonEncode({
      'images': images,
      'info': {'version': 1, 'author': 'xcode'},
    }),
  );
  File(
    p.join(p.dirname(root), 'slots.json'),
  ).writeAsStringSync(const JsonEncoder.withIndent(' ').convert(slots));
}

Future<void> _stage(String xcassets, String bundle) async {
  const fs = ToolFileSystem();
  final result = AssetCatalogReader(fs, p.context).read(xcassets);
  final icon = result.catalog.appIconSet('AppIcon')!;
  final devices = {AssetIdiom.iphone, AssetIdiom.ipad};
  final plist = await AppIconStager(
    fs,
    p.context,
  ).stage(icon, bundleDir: bundle, deviceFamilies: devices);
  File(p.join(bundle, 'Assets.car')).writeAsBytesSync(
    const AssetsCarWriter().write(
      result.catalog,
      readFile: (path) => File(path).readAsBytesSync(),
      deploymentTarget: '13.0',
      appIconName: 'AppIcon',
      targetDevices: devices,
    ),
  );
  File(
    p.join(p.dirname(bundle), 'icons.plist-fragment'),
  ).writeAsStringSync(plist.toXmlFragment());
}

/// Prints which slot key colors appeared in [screenshot] compared with
/// [baseline] (the Home Screen before install), failing when none did.
void _slots_(String screenshot, String slotsJson, String baseline) {
  final shot = img.decodePng(File(screenshot).readAsBytesSync())!;
  final before = img.decodePng(File(baseline).readAsBytesSync())!;
  final slots = (jsonDecode(File(slotsJson).readAsStringSync()) as List)
      .cast<Map<String, Object?>>();
  final counts = List.filled(slots.length, 0);
  for (final px in shot) {
    final old = before.getPixel(px.x, px.y);
    if (old.r == px.r && old.g == px.g && old.b == px.b) continue;
    for (final (i, slot) in slots.indexed) {
      final rgb = (slot['rgb']! as List).cast<int>();
      if ((px.r - rgb[0]).abs() <= 6 &&
          (px.g - rgb[1]).abs() <= 6 &&
          (px.b - rgb[2]).abs() <= 6) {
        counts[i]++;
      }
    }
  }
  final seen = [
    for (final (i, slot) in slots.indexed)
      if (counts[i] > 200) '${slot['slot']} (${counts[i]} px)',
  ];
  stdout.writeln(seen.isEmpty ? 'NO ICON (blank/default)' : seen.join(', '));
  if (seen.isEmpty) exitCode = 1;
}

Future<void> main(List<String> args) async {
  switch (args) {
    case ['fixture', final root]:
      _fixture(root);
    case ['stage', final xcassets, final bundle]:
      await _stage(xcassets, bundle);
    case ['slots', final screenshot, final slotsJson, final baseline]:
      _slots_(screenshot, slotsJson, baseline);
    default:
      stderr.writeln(
        'usage: xcross_bundle.dart fixture <dir.xcassets> | '
        'stage <xcassets> <App.app> | '
        'slots <screenshot.png> <slots.json> <baseline.png>',
      );
      exitCode = 2;
  }
}
