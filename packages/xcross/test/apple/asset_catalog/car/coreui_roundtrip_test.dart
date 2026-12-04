// Opt-in round trip through Apple's own CoreUI: builds a catalog with
// non-trivial artwork, compiles it with xcross (and actool as a control),
// then renders every image/icon/color with tool/coreui_verify.
//
// Run: XCROSS_COREUI_VERIFY=1 dart test test/apple/asset_catalog/car/coreui_roundtrip_test.dart
// Set XCROSS_COREUI_KEEP=<dir> to keep the catalog, cars, PNG dumps and
// JSON reports for inspection.
@TestOn('mac-os')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog_reader.dart';
import 'package:xcross/src/shared/apple/asset_catalog/assets_car_writer.dart';

import '../../support/native_test_file_system.dart';

/// Legacy Flutter AppIcon entries: (idiom, point size, scale).
const _icons = [
  ('iphone', '20', 2), ('iphone', '20', 3), //
  ('iphone', '29', 1), ('iphone', '29', 2), ('iphone', '29', 3),
  ('iphone', '40', 2), ('iphone', '40', 3),
  ('iphone', '60', 2), ('iphone', '60', 3),
  ('ipad', '20', 1), ('ipad', '20', 2),
  ('ipad', '29', 1), ('ipad', '29', 2),
  ('ipad', '40', 1), ('ipad', '40', 2),
  ('ipad', '76', 1), ('ipad', '76', 2),
  ('ipad', '83.5', 2),
  ('ios-marketing', '1024', 1),
];

/// Opaque diagonal gradient with a hard edge, so stride/skew bugs show.
img.Image _iconArt(int size) {
  final image = img.Image(width: size, height: size);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final edge = x == y || x > size * 3 ~/ 4;
      image.setPixelRgb(
        x,
        y,
        edge ? 255 : x * 255 ~/ size,
        edge ? 255 : y * 255 ~/ size,
        (x + y) * 127 ~/ size,
      );
    }
  }
  return image;
}

/// Translucent gradient (alpha ramps along x) at an odd width.
img.Image _translucent(int w, int h) {
  final image = img.Image(width: w, height: h, numChannels: 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      image.setPixelRgba(
        x,
        y,
        200,
        y * 255 ~/ h,
        40,
        math.max(1, x * 255 ~/ (w - 1)),
      );
    }
  }
  return image;
}

@internal
/// Writes the fixture catalog to [root] (an `.xcassets` directory).
void writeFixtureCatalog(String root) {
  void put(String rel, Object content) {
    final f = File(p.join(root, rel))..parent.createSync(recursive: true);
    content is List<int>
        ? f.writeAsBytesSync(content)
        : f.writeAsStringSync(content as String);
  }

  put('Contents.json', '{"info":{"version":1,"author":"xcode"}}');
  final icons = <Map<String, Object>>[];
  for (final (idiom, size, scale) in _icons) {
    final name = 'Icon-$idiom-${size}x$size@${scale}x.png';
    final px = (double.parse(size) * scale).round();
    put('AppIcon.appiconset/$name', img.encodePng(_iconArt(px)));
    icons.add({
      'idiom': idiom,
      'size': '${size}x$size',
      'scale': '${scale}x',
      'filename': name,
    });
  }
  put('AppIcon.appiconset/Contents.json', jsonEncode({'images': icons}));
  final pics = <Map<String, Object>>[];
  for (final scale in [1, 2, 3]) {
    final name = 'glass@${scale}x.png';
    put(
      'Glass.imageset/$name',
      img.encodePng(_translucent(29 * scale, 13 * scale)),
    );
    pics.add({'idiom': 'universal', 'scale': '${scale}x', 'filename': name});
  }
  put('Glass.imageset/Contents.json', jsonEncode({'images': pics}));
  put(
    'Brand.colorset/Contents.json',
    jsonEncode({
      'colors': [
        {
          'idiom': 'universal',
          'color': {
            'color-space': 'srgb',
            'components': {
              'red': '0.200',
              'green': '0.400',
              'blue': '0.800',
              'alpha': '1.000',
            },
          },
        },
      ],
    }),
  );
}

@internal
/// Compiles [xcassets] with the current xcross writer into [carPath].
void writeXcrossCar(String xcassets, String carPath) {
  const fs = NativeTestFileSystem();
  final result = AssetCatalogReader(fs, p.context).read(xcassets);
  final car = const AssetsCarWriter().write(
    result.catalog,
    readFile: (path) => File(path).readAsBytesSync(),
    deploymentTarget: '13.0',
    appIconName: 'AppIcon',
  );
  File(carPath)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(car);
}

String? _skipReason() {
  if (!Platform.isMacOS) return 'macOS only';
  if (Platform.environment['XCROSS_COREUI_VERIFY'] != '1') {
    return 'opt-in: set XCROSS_COREUI_VERIFY=1';
  }
  if (!Directory(
    '/System/Library/PrivateFrameworks/CoreUI.framework',
  ).existsSync()) {
    return 'CoreUI.framework not available';
  }
  return null;
}

void main() {
  final skip = _skipReason();
  late Directory work;
  late String xcassets;
  final script = p.join('tool', 'coreui_verify', 'run.sh');

  setUpAll(() {
    if (skip != null) return;
    final keep = Platform.environment['XCROSS_COREUI_KEEP'];
    work = keep != null
        ? (Directory(keep)..createSync(recursive: true))
        : Directory.systemTemp.createTempSync('coreui_rt');
    xcassets = p.join(work.path, 'Fixture.xcassets');
    if (Directory(xcassets).existsSync()) {
      Directory(xcassets).deleteSync(recursive: true);
    }
    writeFixtureCatalog(xcassets);
  });

  tearDownAll(() {
    if (skip == null && Platform.environment['XCROSS_COREUI_KEEP'] == null) {
      work.deleteSync(recursive: true);
    }
  });

  Map<String, Object?> verify(String car, String label) {
    final report = p.join(work.path, '$label.json');
    final r = Process.runSync(script, [
      car,
      '--source',
      xcassets,
      '--png-dir',
      p.join(work.path, '$label-png'),
      '--json',
      report,
    ]);
    printOnFailure('${r.stderr}');
    expect(File(report).existsSync(), isTrue, reason: '${r.stderr}');
    final json = jsonDecode(File(report).readAsStringSync()) as Map;
    expect(json['problems'], isEmpty, reason: '${r.stderr}');
    expect(r.exitCode, 0);
    return json.cast();
  }

  test('actool output passes the CoreUI verifier (control)', () {
    final out = p.join(work.path, 'actool');
    Directory(out).createSync(recursive: true);
    final r = Process.runSync('xcrun', [
      'actool',
      xcassets,
      '--compile',
      out,
      '--platform',
      'iphoneos',
      '--minimum-deployment-target',
      '13.0',
      '--app-icon',
      'AppIcon',
      '--target-device',
      'iphone',
      '--target-device',
      'ipad',
      '--output-partial-info-plist',
      p.join(out, 'partial.plist'),
    ]);
    if (r.exitCode != 0) markTestSkipped('actool unavailable: ${r.stderr}');
    if (r.exitCode != 0) return;
    verify(p.join(out, 'Assets.car'), 'actool');
  }, skip: skip);

  test('xcross output renders identically through CoreUI', () {
    final car = p.join(work.path, 'xcross', 'Assets.car');
    writeXcrossCar(xcassets, car);
    verify(car, 'xcross');
  }, skip: skip);
}
