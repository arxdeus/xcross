// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

// Opt-in round trip through Apple's own CoreUI: builds a catalog with
// non-trivial artwork, compiles it with xcross (and actool as a control),
// then renders every image/icon/color with tool/coreui_verify.
//
// Run: XCROSS_COREUI_VERIFY=1 dart pub global run hottest test/apple/asset_catalog/car/coreui_roundtrip_test.dart
// Set XCROSS_COREUI_KEEP=<dir> to keep the catalog, cars, PNG dumps and
// JSON reports for inspection.
@TestOn('mac-os')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog_reader.dart';
import 'package:xcross/src/shared/apple/asset_catalog/assets_car_writer.dart';

import '../../support/native_test_file_system.dart';
import 'assets_car_writer_test.dart';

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
/// A one-page 10x6 pt PDF: a green background with a red 4x2 pt square.
String get minimalPdf {
  const content = '0 0.6 0.2 rg 0 0 10 6 re f 1 0 0 rg 2 2 4 2 re f';
  const page =
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 10 6] '
      '/Contents 4 0 R /Resources << >> >>';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    page,
    '<< /Length ${content.length} >>\nstream\n$content\nendstream',
  ];
  final out = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (final (i, body) in objects.indexed) {
    offsets.add(out.length);
    out.write('${i + 1} 0 obj\n$body\nendobj\n');
  }
  final xref = out.length;
  out.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final o in offsets) {
    out.write('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  out.write(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  return out.toString();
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
  // Vector sets: pixel-aligned shapes, so any rasterizer agrees with
  // CoreSVG/CoreGraphics exactly.
  put(
    'Vector.imageset/v.svg',
    '<svg xmlns="http://www.w3.org/2000/svg" width="12" height="8"> '
        '<rect width="12" height="8" fill="#204080"/> '
        '<rect x="2" y="2" width="4" height="4" fill="#f0c020"/></svg>',
  );
  put(
    'Vector.imageset/Contents.json',
    jsonEncode({
      'images': [
        {'idiom': 'universal', 'filename': 'v.svg'},
      ],
      'properties': {'template-rendering-intent': 'original'},
    }),
  );
  put('Doc.imageset/d.pdf', minimalPdf);
  put(
    'Doc.imageset/Contents.json',
    jsonEncode({
      'images': [
        {'idiom': 'universal', 'filename': 'd.pdf'},
      ],
      'properties': {'preserves-vector-representation': true},
    }),
  );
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

/// Image sets in the large fixture: more than 510 facets, so FACETKEYS,
/// BITMAPKEYS (126 per 1 KiB page) and RENDITIONS (510 per 4 KiB page)
/// all need branch pages.
const _largeSets = 530;

@internal
/// Writes a catalog with [_largeSets] small image sets (every third one
/// also @2x) and a few color sets to [root].
void writeLargeCatalog(String root) {
  void put(String rel, Object content) {
    final f = File(p.join(root, rel))..parent.createSync(recursive: true);
    content is List<int>
        ? f.writeAsBytesSync(content)
        : f.writeAsStringSync(content as String);
  }

  put('Contents.json', '{"info":{"version":1,"author":"xcode"}}');
  for (var i = 0; i < _largeSets; i++) {
    final name = 'Item${i.toString().padLeft(4, '0')}';
    final images = <Map<String, Object>>[];
    for (final scale in [1, if (i % 3 == 0) 2]) {
      final art = img.Image(width: 5 * scale, height: 3 * scale);
      for (var y = 0; y < art.height; y++) {
        for (var x = 0; x < art.width; x++) {
          art.setPixelRgb(x, y, i & 0xFF, (i >> 8) * 64 + x * 9, y * 40);
        }
      }
      final file = 'i@${scale}x.png';
      put('$name.imageset/$file', img.encodePng(art));
      images.add({
        'idiom': 'universal',
        'scale': '${scale}x',
        'filename': file,
      });
    }
    put('$name.imageset/Contents.json', jsonEncode({'images': images}));
  }
  for (var i = 0; i < 5; i++) {
    put(
      'Tint$i.colorset/Contents.json',
      jsonEncode({
        'colors': [
          {
            'idiom': 'universal',
            'color': {
              'color-space': 'srgb',
              'components': {
                'red': '${i * 50}',
                'green': '0.500',
                'blue': '0x${(i * 40).toRadixString(16)}',
                'alpha': '1.000',
              },
            },
          },
        ],
      }),
    );
  }
}

/// Real-file catalogs: name, sets (image set name to fixture), whether
/// actool compiles them (it leaves AVIF out), and the verifier tolerance.
///
/// All must match ImageIO's decode within the verifier's default tolerance,
/// except a Display P3 HEIC with colors outside sRGB: ColorSync maps those
/// differently from our clip in linear sRGB (up to 16 levels on about 6% of
/// this fixture's pixels; in-gamut pixels agree within 2).
const _mediaCatalogs = [
  (
    'Color',
    {
      'P3Png': 'color/display_p3.png',
      'P3Jpeg': 'color/display_p3.jpg',
      'AdobeRgb': 'color/adobe_rgb.png',
      'Bt2020': 'color/bt2020.png',
      'Gray': 'color/gray.png',
    },
    true,
    null,
  ),
  (
    'Heic',
    {
      'HeicRgb': 'heif/sips_rgb.heic',
      'HeicRgba': 'heif/sips_rgba.heic',
      'HeicGrid': 'heif/sips_grid.heic',
    },
    true,
    null,
  ),
  ('HeicP3', {'HeicP3': 'color/display_p3.heic'}, true, 16),
  (
    'Avif',
    {
      'Avif420': 'heif/avif420.avif',
      'AvifAlpha': 'heif/avif444_alpha.avif',
      'AvifGrid': 'heif/avif_grid.avif',
    },
    false,
    null,
  ),
];

/// Writes a catalog of [sets] (one universal 1x image each) to [root].
void _writeMediaCatalog(String root, Map<String, String> sets) {
  // Resolved through the package, so the working directory does not matter.
  final fixtures = Isolate.resolvePackageUriSync(
    Uri.parse('package:image_codec/'),
  )!.resolve('../test/fixtures').toFilePath();
  File(p.join(root, 'Contents.json'))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync('{"info":{"version":1,"author":"xcode"}}');
  for (final MapEntry(key: name, value: rel) in sets.entries) {
    final file = p.basename(rel);
    final dir = p.join(root, '$name.imageset');
    Directory(dir).createSync(recursive: true);
    File(p.join(fixtures, rel)).copySync(p.join(dir, file));
    File(p.join(dir, 'Contents.json')).writeAsStringSync(
      jsonEncode({
        'images': [
          {'idiom': 'universal', 'scale': '1x', 'filename': file},
        ],
      }),
    );
  }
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

  Map<String, Object?> verify(
    String car,
    String label, {
    String? source,
    num? tolerance,
  }) {
    final report = p.join(work.path, '$label.json');
    final r = Process.runSync(script, [
      car,
      '--source',
      source ?? xcassets,
      '--png-dir',
      p.join(work.path, '$label-png'),
      if (tolerance != null) ...['--tolerance', '$tolerance'],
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

  List<Map<String, Object?>> logicalAssets(String car) {
    final result = Process.runSync('xcrun', ['assetutil', '--info', car]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final rows = (jsonDecode(result.stdout as String) as List<Object?>)
        .cast<Map<String, Object?>>();
    return [
      for (final row in rows)
        if (row['AssetType'] != 'PackedImage')
          {
            for (final key in const [
              'Platform',
              'PlatformVersion',
              'Appearances',
              'AssetType',
              'Name',
              'RenditionName',
              'Idiom',
              'Subtype',
              'Scale',
              'PixelWidth',
              'PixelHeight',
              'Template Mode',
            ])
              if (row.containsKey(key)) key: row[key],
          },
    ];
  }

  test('xcross matches actool logical assets and CoreUI control', () {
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
    final control = p.join(out, 'Assets.car');
    verify(control, 'actool');
    final car = p.join(work.path, 'metadata', 'Assets.car');
    writeXcrossCar(xcassets, car);
    expect(logicalAssets(car), unorderedEquals(logicalAssets(control)));
  }, skip: skip);

  test('xcross output renders identically through CoreUI', () {
    final car = p.join(work.path, 'xcross', 'Assets.car');
    writeXcrossCar(xcassets, car);
    verify(car, 'xcross');
  }, skip: skip);

  group('large catalog (multi-page BOM trees)', () {
    late String large;
    setUpAll(() {
      if (skip != null) return;
      large = p.join(work.path, 'Large.xcassets');
      if (Directory(large).existsSync()) {
        Directory(large).deleteSync(recursive: true);
      }
      writeLargeCatalog(large);
    });

    test('actool output passes the CoreUI verifier (control)', () {
      final out = p.join(work.path, 'actool-large');
      Directory(out).createSync(recursive: true);
      final r = Process.runSync('xcrun', [
        'actool',
        large,
        '--compile',
        out,
        '--platform',
        'iphoneos',
        '--minimum-deployment-target',
        '13.0',
        '--target-device',
        'iphone',
        '--output-partial-info-plist',
        p.join(out, 'partial.plist'),
      ]);
      if (r.exitCode != 0) markTestSkipped('actool unavailable: ${r.stderr}');
      if (r.exitCode != 0) return;
      verify(p.join(out, 'Assets.car'), 'actool-large', source: large);
    }, skip: skip);

    test('xcross output with branch pages renders through CoreUI', () {
      final car = p.join(work.path, 'xcross-large', 'Assets.car');
      writeXcrossCar(large, car);
      final bom = BomTestReader(File(car).readAsBytesSync());
      expect(bom.tree('RENDITIONS').length, greaterThan(510));
      expect(bom.tree('FACETKEYS').length, _largeSets + 5);
      expect(bom.inlineTree('BITMAPKEYS').length, _largeSets + 5);
      for (final name in ['RENDITIONS', 'FACETKEYS', 'BITMAPKEYS']) {
        final tree = ByteData.sublistView(bom.variable(name));
        final root = ByteData.sublistView(bom.block(tree.getUint32(8)));
        expect(root.getUint16(0), 0, reason: '$name root is a branch page');
      }
      verify(car, 'xcross-large', source: large);
    }, skip: skip);
  });

  for (final (label, sets, actool, tolerance) in _mediaCatalogs) {
    group('$label images', () {
      late String media;
      setUpAll(() {
        if (skip != null) return;
        media = p.join(work.path, '$label.xcassets');
        if (Directory(media).existsSync()) {
          Directory(media).deleteSync(recursive: true);
        }
        _writeMediaCatalog(media, sets);
      });

      test('actool output passes the CoreUI verifier (control)', () {
        final out = p.join(work.path, 'actool-$label');
        Directory(out).createSync(recursive: true);
        final r = Process.runSync('xcrun', [
          'actool',
          media,
          '--compile',
          out,
          '--platform',
          'iphoneos',
          '--minimum-deployment-target',
          '13.0',
          '--target-device',
          'iphone',
          '--output-partial-info-plist',
          p.join(out, 'partial.plist'),
        ]);
        if (r.exitCode != 0) markTestSkipped('actool unavailable: ${r.stderr}');
        if (r.exitCode != 0) return;
        verify(p.join(out, 'Assets.car'), 'actool-$label', source: media);
      }, skip: skip ?? (actool ? null : 'actool leaves $label out'));

      test('xcross output matches the sources through CoreUI', () {
        final car = p.join(work.path, 'xcross-$label', 'Assets.car');
        writeXcrossCar(media, car);
        verify(car, 'xcross-$label', source: media, tolerance: tolerance);
      }, skip: skip);
    });
  }
}
