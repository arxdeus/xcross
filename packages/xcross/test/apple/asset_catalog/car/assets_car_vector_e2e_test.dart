// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:image_codec/shared/vector/pdf_image.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/asset_catalog/assets_car_writer.dart';

import 'assets_car_writer_test.dart';
import 'lzfse_writer_test.dart';

/// End to end: real SVG and PDF documents through the default
/// [AssetsCarWriter] (real parsers and rasterizers), read back from the BOM.
/// The image_codec fixtures are resolved through its package URI, so the
/// working directory does not matter.
final _fixtures = Isolate.resolvePackageUriSync(
  Uri.parse('package:image_codec/'),
)!.resolve('../test/fixtures').toFilePath();

int _u16(Uint8List b, int o) =>
    ByteData.sublistView(b).getUint16(o, Endian.little);
int _u32(Uint8List b, int o) =>
    ByteData.sublistView(b).getUint32(o, Endian.little);

/// A rendition of the car: its key attributes and CSI.
typedef _Rendition = ({int scale, int part, Uint8List csi});

List<_Rendition> _renditions(Uint8List car) {
  final bom = BomTestReader(car);
  final format = bom.variable('KEYFORMAT');
  final attrs = [
    for (var i = 0; i < _u32(format, 8); i++) _u32(format, 12 + i * 4),
  ];
  int token(Uint8List key, int attribute) {
    final i = attrs.indexOf(attribute);
    return i < 0 ? 0 : _u16(key, i * 2);
  }

  return [
    for (final (key, csi) in bom.tree('RENDITIONS'))
      (scale: token(key, 12), part: token(key, 2), csi: csi),
  ];
}

int _width(Uint8List csi) => _u32(csi, 12);
int _height(Uint8List csi) => _u32(csi, 16);
bool _isVector(Uint8List csi) => _u16(csi, 36) == 9;
String _format(Uint8List csi) => String.fromCharCodes(csi, 24, 28);

/// Decoded premultiplied BGRA of an LZFSE (`MLEC`/`KCBC`) bitmap rendition.
Uint8List _pixels(Uint8List csi) {
  final payload = csi.sublist(184 + _u32(csi, 168));
  expect(String.fromCharCodes(payload, 0, 4), 'MLEC');
  final out = BytesBuilder();
  var p = 16;
  for (var i = 0; i < _u32(payload, 12); i++) {
    final length = _u32(payload, p + 16);
    out.add(LzfseTestDecoder.decode(payload.sublist(p + 20, p + 20 + length)));
    p += 20 + length;
  }
  final rows = out.toBytes();
  final width = _u32(csi, 12);
  final height = _u32(csi, 16);
  final stride = rows.length ~/ height;
  final gray = _u32(csi, 24) == 0x47413820;
  final pixels = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final src = y * stride + x * (gray ? 2 : 4);
      final dest = (y * width + x) * 4;
      if (gray) {
        pixels.fillRange(dest, dest + 3, rows[src]);
        pixels[dest + 3] = rows[src + 1];
      } else {
        pixels.setRange(dest, dest + 4, rows, src);
      }
    }
  }
  return pixels;
}

/// Mean per-channel difference between premultiplied [bgra] and the PNG
/// at [path].
double _meanDiff(Uint8List bgra, String path) {
  final ref = img.decodePng(File(path).readAsBytesSync())!;
  var sum = 0;
  for (final p in ref) {
    final o = (p.y * ref.width + p.x) * 4;
    final a = p.a.toInt();
    final exp = [
      (p.b.toInt() * a + 127) ~/ 255,
      (p.g.toInt() * a + 127) ~/ 255,
      (p.r.toInt() * a + 127) ~/ 255,
      a,
    ];
    for (var c = 0; c < 4; c++) {
      sum += (bgra[o + c] - exp[c]).abs();
    }
  }
  return sum / (ref.width * ref.height * 4);
}

Uint8List _compile(
  String file, {
  bool preserve = false,
  List<String>? warnings,
}) => const AssetsCarWriter().write(
  AssetCatalog(
    path: '/c',
    imageSets: [
      ImageSetAsset(
        name: 'V',
        preservesVectorRepresentation: preserve,
        images: [ImageSetEntry(filePath: file, singleScale: true)],
      ),
    ],
  ),
  readFile: (path) => File(path).readAsBytesSync(),
  deploymentTarget: '15.0',
  onWarning: warnings?.add,
);

void main() {
  group('SVG image sets match actool at 1x, 2x and 3x', () {
    // Same documents and tolerances as svg_image_test's actool group.
    final dir = '$_fixtures/svg/actool';
    for (final (name, mean) in [
      ('feather-anchor', 0.5),
      ('hero-academic-cap', 0.5),
      ('ms-settings', 0.5),
      ('illustrator-logo', 1.0),
      ('figma-card', 2.5),
    ]) {
      test(name, () {
        final svg = '$dir/$name.svg';
        final warnings = <String>[];
        final all = _renditions(_compile(svg, warnings: warnings));
        expect(warnings, isEmpty);
        final vectors = all.where((r) => _isVector(r.csi)).toList();
        expect(vectors, hasLength(1), reason: 'the SVG document');
        expect(vectors.single.scale, 0);
        expect(
          vectors.single.csi.sublist(184 + _u32(vectors.single.csi, 168)),
          containsAllInOrder(File(svg).readAsBytesSync().take(16)),
        );
        final bitmaps = {
          for (final r in all)
            if (!_isVector(r.csi)) r.scale: r.csi,
        };
        expect(bitmaps.keys.toSet(), {1, 2, 3});
        for (final scale in [1, 2, 3]) {
          final ref = img.decodePng(
            File('$dir/$name@${scale}x.png').readAsBytesSync(),
          )!;
          final csi = bitmaps[scale]!;
          expect(
            (_width(csi), _height(csi)),
            (ref.width, ref.height),
            reason: '@${scale}x',
          );
          expect(_u32(csi, 20), scale * 100);
          expect(_u32(csi, 8), 0x14, reason: 'vector-based, automatic');
          final d = _meanDiff(_pixels(csi), '$dir/$name@${scale}x.png');
          expect(d, lessThan(mean), reason: '$name@${scale}x');
        }
      });
    }
  });

  group('PDF image sets', () {
    for (final name in ['shapes', 'gradient', 'image']) {
      test('$name at 1x, 2x and 3x plus the document', () {
        final path = '$_fixtures/pdf/$name.pdf';
        final bytes = File(path).readAsBytesSync();
        final pdf = PdfImage.parse(bytes, path);
        final all = _renditions(_compile(path, preserve: true));
        final vectors = all.where((r) => _isVector(r.csi)).toList();
        expect(vectors, hasLength(1), reason: 'the PDF document');
        expect(_format(vectors.single.csi), ' FDP');
        final bitmaps = {
          for (final r in all)
            if (!_isVector(r.csi)) r.scale: r.csi,
        };
        expect(bitmaps.keys.toSet(), {1, 2, 3});
        for (final scale in [1, 2, 3]) {
          final csi = bitmaps[scale]!;
          expect(_width(csi), (pdf.width * scale).round(), reason: '@$scale');
          expect(_height(csi), (pdf.height * scale).round());
          expect(_u32(csi, 8), 0x114, reason: 'vector, automatic, preserved');
          // The stored pixels are the rasterizer's, losslessly.
          expect(_pixels(csi), pdf.rasterize(scale.toDouble()).bgra);
        }
      });
    }
  });
}
