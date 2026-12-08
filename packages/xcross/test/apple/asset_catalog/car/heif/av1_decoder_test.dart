// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_decoder.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/heif_decoder.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/yuv_image.dart';

const _av1 = 'test/apple/asset_catalog/car/fixtures/av1';
const _heif = 'test/apple/asset_catalog/car/fixtures/heif';

/// FNV-1a (32-bit) over every sample of Y, U, V in order. The expected
/// values were computed from dav1d 1.x raw output (film grain applied).
int _hash(YuvImage img) {
  var h = 0x811c9dc5;
  for (final p in [img.y, img.u, img.v]) {
    for (final v in p) {
      h = ((h ^ v) * 0x01000193) & 0xffffffff;
    }
  }
  return h;
}

/// Decodes every `av01` item of an AVIF, or a raw OBU stream (`.obu`).
List<YuvImage> _decodeAll(String path) {
  final bytes = File(path).readAsBytesSync();
  if (path.endsWith('.obu')) return [Av1Decoder.decode(Uint8List(0), bytes)];
  final f = HeifFile.parse(bytes);
  final items = f.items.values.where((i) => i.type == 'av01').toList()
    ..sort((a, b) => a.id.compareTo(b.id));
  return [
    for (final i in items)
      Av1Decoder.decode(
        i.property<Av1CProperty>()?.configObus ?? Uint8List(0),
        f.itemData(i),
      ),
  ];
}

void main() {
  group('Av1Decoder bit-exact vs dav1d', () {
    // name: (width, height, bitDepth, chroma, hashes per av01 item)
    final cases = <String, (int, int, int, ChromaFormat, List<int>)>{
      '$_av1/alpha_420_12bit.avif': (
        97,
        61,
        12,
        ChromaFormat.yuv420,
        [0x76536418, 0xc6fa6e06],
      ),
      '$_av1/delta_q_lf.obu': (333, 217, 8, ChromaFormat.yuv420, [0x3be81a0d]),
      '$_av1/filter_422_12bit.avif': (
        200,
        150,
        12,
        ChromaFormat.yuv422,
        [0x2b6e2d3b],
      ),
      '$_av1/intrabc_420.obu': (160, 120, 8, ChromaFormat.yuv420, [0xfa612cbe]),
      '$_av1/lossless_444.avif': (
        160,
        120,
        8,
        ChromaFormat.yuv444,
        [0xe66ce07a],
      ),
      '$_av1/mono_12bit.avif': (
        160,
        120,
        12,
        ChromaFormat.monochrome,
        [0xcf288f7a],
      ),
      '$_av1/palette_420_10bit.avif': (
        333,
        217,
        10,
        ChromaFormat.yuv420,
        [0x24cb00c6],
      ),
      '$_av1/palette_444.avif': (
        160,
        120,
        8,
        ChromaFormat.yuv444,
        [0x28fcec7a],
      ),
      '$_av1/screen_422.avif': (200, 150, 8, ChromaFormat.yuv422, [0x3b28d252]),
      '$_av1/superres_420.obu': (
        333,
        217,
        8,
        ChromaFormat.yuv420,
        [0xa56300a9],
      ),
      // Film grain synthesis (dav1d default, grain applied).
      '$_av1/grain_420.obu': (333, 217, 8, ChromaFormat.yuv420, [0x248e855c]),
      '$_av1/grain_422_12bit.avif': (
        200,
        150,
        12,
        ChromaFormat.yuv422,
        [0x18f2156d],
      ),
      '$_av1/grain_444_10bit.obu': (
        333,
        217,
        10,
        ChromaFormat.yuv444,
        [0x0e81ff20],
      ),
      '$_av1/grain_mono_10bit.avif': (
        333,
        217,
        10,
        ChromaFormat.monochrome,
        [0xe09af8c7],
      ),
      '$_av1/superres_444_10bit.obu': (
        333,
        217,
        10,
        ChromaFormat.yuv444,
        [0xc08040d4],
      ),
    };
    cases.forEach((path, expected) {
      final (w, h, depth, chroma, hashes) = expected;
      test(path.split('/').last, () {
        final images = _decodeAll(path);
        expect(images, hasLength(hashes.length));
        final first = images.first;
        expect((first.width, first.height), (w, h));
        expect(first.bitDepth, depth);
        expect(first.chroma, chroma);
        expect([for (final i in images) _hash(i)], hashes);
      });
    });

    test('applyFilmGrain: false returns the un-grained frame', () {
      final bytes = File('$_av1/grain_420.obu').readAsBytesSync();
      final plain = Av1Decoder.decode(
        Uint8List(0),
        bytes,
        applyFilmGrain: false,
      );
      // dav1d --filmgrain 0.
      expect(_hash(plain), 0x94e928ab);
    });

    test('HEIF fixtures decode', () {
      for (final name in [
        'avif420.avif',
        'avif444_alpha.avif',
        'avif_grid.avif',
        'avif_mono10.avif',
        'avif_xform.avif',
      ]) {
        expect(_decodeAll('$_heif/$name'), isNotEmpty, reason: name);
      }
    });
  });

  group('Av1Decoder errors', () {
    test('rejects garbage', () {
      expect(
        () => Av1Decoder.decode(Uint8List(0), Uint8List.fromList([0x80, 1])),
        throwsFormatException,
      );
      expect(
        () => Av1Decoder.decode(Uint8List(0), Uint8List(0)),
        throwsFormatException,
      );
    });

    test('oversized frame is rejected before allocation', () {
      // Reduced still-picture sequence header claiming 65536x65536,
      // followed by a frame OBU.
      final stream = Uint8List.fromList([
        10, 9, 24, 63, 255, 255, 255, 255, 219, 0, 128, //
        50, 32, ...List.filled(32, 0),
      ]);
      expect(
        () => Av1Decoder.decode(Uint8List(0), stream),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('pixel limit'),
          ),
        ),
      );
    });

    test('random corruption only throws FormatException', () {
      final bytes = File('$_av1/delta_q_lf.obu').readAsBytesSync();
      var seed = 1;
      for (var i = 0; i < 60; i++) {
        final b = Uint8List.fromList(bytes);
        for (var k = 0; k < 4; k++) {
          seed = (seed * 1103515245 + 12345) & 0x7fffffff;
          b[seed % b.length] ^= 1 << (seed % 8);
        }
        try {
          Av1Decoder.decode(Uint8List(0), b);
        } on FormatException {
          // expected for most mutations
        }
      }
    });

    test('truncated tile data throws FormatException', () {
      final bytes = File('$_av1/palette_444.avif').readAsBytesSync();
      final f = HeifFile.parse(bytes);
      final item = f.primary;
      final cfg = item.property<Av1CProperty>()!.configObus;
      final data = f.itemData(item);
      for (final cut in [data.length ~/ 3, data.length ~/ 2]) {
        expect(
          () => Av1Decoder.decode(cfg, Uint8List.sublistView(data, 0, cut)),
          throwsFormatException,
        );
      }
    });
  });
}
