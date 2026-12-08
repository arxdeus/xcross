// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/hevc_decoder.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/yuv_image.dart';

const _fixtures = 'test/apple/asset_catalog/car/fixtures/hevc';

// SHA-256 of FFmpeg's native-format, little-endian planar YUV output.
const _goldens = {
  'odd': 'b075e41bd25e8f4856ba256c13678c5f04f1f2c26fc0808c41c21704c8dfd6fa',
  'b10': 'd3e593ffb66e28f8c9da77c8502b53ced611a23261f207a9491b10e0c6aa5d55',
  'b12': 'd51bbfc7718d56c0f8506ded58c1c3bba21cc41518d3fc2c0a664a7bffea3e05',
  'c422': 'd86ba9dcd2d4c3f56079d6a1df7c35c16d75bcac59795359991fe9e5eb09d9ec',
  'lossless':
      'de57724c416c949d634babf4ee753caa5cf4ad09990c60b0bf850d67ddf1d1b5',
  'slices': '9d373694407d7b9bf9c7b982a5564123aa2708348bcacd6752b119a3eb000d6c',
  // 4:2:2 10-bit, CTU 16, QP 4: exercises the Table 8-3 chroma mode map.
  'c422nxn': 'c5138d657edc65caa6efaa57c12f216fd8c486627df7b1fa41c97d0d3e2d94c1',
  // First picture of JCT-VC RExt conformance QMATRIX_A_RExt_Sony_1: 4:4:4
  // scaling lists with transform skip rotation and implicit RDPCM.
  'qmatrix_rext':
      '329694d16ea3cb4389b5d0982bd669b66b1daaac8bd0fbdba626a9a253266f8f',
  'scl': '766b2db697ce261fa31ca4418bc8224597d502588afdba1ff715b759bd990285',
};

void main() {
  for (final g in _goldens.entries) {
    test('${g.key}: picture matches FFmpeg sample for sample', () {
      final nals = HevcDecoder.splitAnnexB(
        File('$_fixtures/${g.key}.hevc').readAsBytesSync(),
      );
      final sets = <Uint8List>[];
      final sample = BytesBuilder();
      for (final n in nals) {
        final type = (n.first >> 1) & 63;
        if (type >= 32 && type <= 34) {
          sets.add(n);
        } else {
          sample
            ..add([
              n.length >> 24,
              n.length >> 16 & 255,
              n.length >> 8 & 255,
              n.length & 255,
            ])
            ..add(n);
        }
      }
      final image = HevcDecoder.decode(
        sets,
        sample.toBytes(),
        nalLengthSize: 4,
      );
      if (g.key == 'odd') expect((image.width, image.height), (202, 116));
      if (g.key == 'b10') expect(image.bitDepth, 10);
      if (g.key == 'b12') expect(image.chroma, ChromaFormat.yuv444);
      if (g.key == 'c422') expect(image.chroma, ChromaFormat.yuv422);
      final bytes = BytesBuilder();
      for (final plane in [image.y, image.u, image.v]) {
        for (final v in plane) {
          bytes.addByte(v & 255);
          if (image.bitDepth > 8) bytes.addByte(v >> 8);
        }
      }
      expect(sha256.convert(bytes.toBytes()).toString(), g.value);
    });
  }
  test('random corruption only throws FormatException', () {
    final data = File('$_fixtures/c422nxn.hevc').readAsBytesSync();
    var seed = 7;
    for (var i = 0; i < 60; i++) {
      final b = Uint8List.fromList(data);
      for (var k = 0; k < 4; k++) {
        seed = (seed * 1103515245 + 12345) & 0x7fffffff;
        // Keep the parameter sets intact so slice data gets decoded.
        final pos = 200 + seed % (b.length - 200);
        b[pos] ^= 1 << (seed % 8);
      }
      try {
        HevcDecoder.decodeNals(HevcDecoder.splitAnnexB(b));
      } on FormatException {
        // expected for most mutations
      }
    }
  });

  test('rejects malformed length prefix and missing parameter sets', () {
    for (final bytes in [
      [0, 0],
      [0, 0, 0, 5, 1],
      [0, 0, 0, 3, 38, 1, 0xe0],
    ]) {
      expect(
        () => HevcDecoder.decode([], Uint8List.fromList(bytes)),
        throwsFormatException,
      );
    }
  });
}
