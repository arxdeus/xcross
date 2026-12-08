// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/heif_color.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/heif_decoder.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/yuv_image.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/yuv_to_rgb.dart';

const _fixtures = 'test/apple/asset_catalog/car/fixtures/heif';

// --- ISOBMFF builders -------------------------------------------------------

List<int> _u16(int v) => [v >> 8 & 255, v & 255];
List<int> _u32(int v) => [v >> 24 & 255, v >> 16 & 255, v >> 8 & 255, v & 255];
List<int> _box(String type, List<int> body) => [
  ..._u32(body.length + 8),
  ...type.codeUnits,
  ...body,
];
List<int> _full(String type, int version, int flags, List<int> body) =>
    _box(type, [version, ..._u32(flags).sublist(1), ...body]);

/// One item for [_heif]: [data] goes to idat (construction method 1).
@internal
final class HeifTestItem {
  HeifTestItem(
    this.id,
    this.type,
    this.data, {
    this.props = const [],
    this.refs,
  });
  final int id;
  final String type;
  final List<int> data;
  final List<int> props;
  final Map<String, List<int>>? refs;
}

Uint8List _heif(List<HeifTestItem> items, List<List<int>> properties) {
  final idat = <int>[];
  final offsets = <int>[];
  for (final i in items) {
    offsets.add(idat.length);
    idat.addAll(i.data);
  }
  final iloc = _full('iloc', 1, 0, [
    0x44,
    0x00,
    ..._u16(items.length),
    for (var k = 0; k < items.length; k++) ...[
      ..._u16(items[k].id),
      ..._u16(1),
      ..._u16(0),
      ..._u16(1),
      ..._u32(offsets[k]),
      ..._u32(items[k].data.length),
    ],
  ]);
  final iinf = _full('iinf', 0, 0, [
    ..._u16(items.length),
    for (final i in items)
      ..._full('infe', 2, 0, [
        ..._u16(i.id),
        ..._u16(0),
        ...i.type.codeUnits,
        0,
      ]),
  ]);
  final iref = _full('iref', 0, 0, [
    for (final i in items)
      for (final e in (i.refs ?? const <String, List<int>>{}).entries)
        ..._box(e.key, [
          ..._u16(i.id),
          ..._u16(e.value.length),
          for (final t in e.value) ..._u16(t),
        ]),
  ]);
  final ipma = _full('ipma', 0, 0, [
    ..._u32(items.length),
    for (final i in items) ...[..._u16(i.id), i.props.length, ...i.props],
  ]);
  final meta = _full('meta', 0, 0, [
    ..._full('hdlr', 0, 0, [
      ..._u32(0),
      ...'pict'.codeUnits,
      ...List.filled(13, 0),
    ]),
    ..._full('pitm', 0, 0, _u16(items.first.id)),
    ...iinf,
    ...iloc,
    ...iref,
    ..._box('iprp', [
      ..._box('ipco', [for (final p in properties) ...p]),
      ...ipma,
    ]),
    ..._box('idat', idat),
  ]);
  return Uint8List.fromList([
    ..._box('ftyp', [...'heic'.codeUnits, ..._u32(0), ...'mif1'.codeUnits]),
    ...meta,
  ]);
}

List<int> _hvcC() => _box('hvcC', [
  1,
  ...List.filled(20, 0),
  0xff, // lengthSizeMinusOne = 3
  1, // one array
  0x20, ..._u16(1), ..._u16(2), 0x40, 0x01, // a fake VPS
]);

/// Full-range 8-bit 4:4:4 picture whose RGB equals ([r], [g], [b]) per pixel.
YuvImage _gbr(int w, int h, int Function(int x, int y, int c) px) {
  final y = Uint16List(w * h);
  final u = Uint16List(w * h);
  final v = Uint16List(w * h);
  for (var j = 0; j < h; j++) {
    for (var i = 0; i < w; i++) {
      y[j * w + i] = px(i, j, 1);
      u[j * w + i] = px(i, j, 2);
      v[j * w + i] = px(i, j, 0);
    }
  }
  return YuvImage(
    width: w,
    height: h,
    bitDepth: 8,
    chroma: ChromaFormat.yuv444,
    y: y,
    u: u,
    v: v,
    colorInfo: const YuvColorInfo(matrixCoefficients: 0, fullRange: true),
  );
}

YuvImage _mono(int w, int h, int value) => YuvImage(
  width: w,
  height: h,
  bitDepth: 8,
  chroma: ChromaFormat.monochrome,
  y: Uint16List(w * h)..fillRange(0, w * h, value),
  u: Uint16List(0),
  v: Uint16List(0),
  colorInfo: const YuvColorInfo(fullRange: true),
);

List<int> _px(BitmapSource s, int x, int y) {
  final o = (y * s.width + x) * 4;
  return s.bgra.sublist(o, o + 4);
}

BitmapSource _decodeFake(
  Uint8List bytes,
  YuvImage Function(Uint8List sample) decode,
) => HeifDecoder.decodeWith(
  bytes,
  'a.heic',
  hevc: (ps, sample, n) {
    expect(n, 4);
    expect(ps.single, [0x40, 0x01]);
    return decode(sample);
  },
  av1: (_, s) => decode(s),
);

/// Mean absolute difference and max difference over RGBA (unpremultiplied
/// reference vs premultiplied BGRA output).
(double, int) _compare(BitmapSource s, img.Image ref) {
  var sum = 0;
  var maxDiff = 0;
  for (final p in ref) {
    final o = (p.y * s.width + p.x) * 4;
    // References may be 16-bit (avif_mono10): compare at 8 bits.
    int c8(num v) => (v * 255).round();
    final a = c8(p.aNormalized);
    final exp = [
      (c8(p.bNormalized) * a + 127) ~/ 255,
      (c8(p.gNormalized) * a + 127) ~/ 255,
      (c8(p.rNormalized) * a + 127) ~/ 255,
      a,
    ];
    for (var c = 0; c < 4; c++) {
      final d = (s.bgra[o + c] - exp[c]).abs();
      sum += d;
      maxDiff = math.max(maxDiff, d);
    }
  }
  return (sum / (ref.width * ref.height * 4), maxDiff);
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

void main() {
  group('YuvConverter', () {
    YuvImage one(int y, int u, int v, {int bd = 8, YuvColorInfo? info}) =>
        YuvImage(
          width: 1,
          height: 1,
          bitDepth: bd,
          chroma: ChromaFormat.yuv420,
          y: Uint16List.fromList([y]),
          u: Uint16List.fromList([u]),
          v: Uint16List.fromList([v]),
          colorInfo: info ?? const YuvColorInfo(),
        );

    test('limited range BT.601 default: black, white, red', () {
      expect(YuvConverter.toRgb(one(16, 128, 128)).data, [0, 0, 0]);
      expect(YuvConverter.toRgb(one(235, 128, 128)).data, [255, 255, 255]);
      // BT.601 limited red: Y=81 Cb=90 Cr=240.
      final red = YuvConverter.toRgb(one(81, 90, 240)).data;
      expect(red[0], closeTo(255, 2));
      expect(red[1], closeTo(0, 2));
      expect(red[2], closeTo(0, 2));
    });

    test('BT.709 full range from bitstream, nclx overrides', () {
      const info = YuvColorInfo(matrixCoefficients: 1, fullRange: true);
      // BT.709 full red: Y=54.2 Cb=99 Cr=255.5.
      final red = YuvConverter.toRgb(one(54, 99, 255, info: info)).data;
      expect(red[0], closeTo(255, 2));
      expect(red[1], closeTo(0, 2));
      expect(red[2], closeTo(0, 3));
      // Limited-range override makes Y=16 black.
      final black = YuvConverter.toRgb(
        one(16, 128, 128, info: info),
        matrix: 6,
        fullRange: false,
      ).data;
      expect(black, [0, 0, 0]);
    });

    test('BT.2020 and 10-bit', () {
      const info = YuvColorInfo(matrixCoefficients: 9, fullRange: false);
      expect(YuvConverter.toRgb(one(940, 512, 512, bd: 10, info: info)).data, [
        255,
        255,
        255,
      ]);
      expect(YuvConverter.toRgb(one(64, 512, 512, bd: 10, info: info)).data, [
        0,
        0,
        0,
      ]);
    });

    test('identity matrix maps GBR', () {
      final s = YuvConverter.toRgb(_gbr(1, 1, (_, _, c) => [10, 20, 30][c]));
      expect(s.data, [10, 20, 30]);
    });

    test('alpha: full range by default, limited when signalled', () {
      expect(YuvConverter.toAlpha(_mono(1, 1, 128)).data, [128]);
      expect(YuvConverter.toAlpha(_mono(1, 1, 235), fullRange: false).data, [
        255,
      ]);
    });
  });

  group('HeifColorTransform', () {
    List<int> apply(int? p, int? t, double r, double g, double b) {
      final out = Uint8List(3);
      HeifColorTransform.of(p, t)!.apply(r, g, b, out, 0);
      return out;
    }

    test('sRGB-like inputs need no transform', () {
      expect(HeifColorTransform.of(1, 13), isNull);
      expect(HeifColorTransform.of(null, null), isNull);
      expect(HeifColorTransform.of(2, 2), isNull);
    });

    test('P3 and BT.2020 white stay white, P3 red clips to sRGB red', () {
      expect(apply(12, 13, 1, 1, 1), [255, 255, 255]);
      expect(apply(9, 1, 1, 1, 1), [255, 255, 255]);
      expect(apply(12, 13, 1, 0, 0), [255, 0, 0]);
      // A mid P3 grey is unchanged.
      expect(apply(12, 13, 0.5, 0.5, 0.5), everyElement(closeTo(128, 1)));
    });

    test('PQ: 203 nits is near diffuse white, black stays black', () {
      // PQ code value of 203 nits is about 0.5807.
      final w = apply(9, 16, 0.5807, 0.5807, 0.5807);
      expect(w, everyElement(inInclusiveRange(240, 255)));
      expect(apply(9, 16, 0, 0, 0), [0, 0, 0]);
      // 10000 nits rolls off to white instead of wrapping.
      expect(apply(9, 16, 1, 1, 1), [255, 255, 255]);
    });

    test('HLG: mid grey is mid, peak is white', () {
      final g = apply(9, 18, 0.5, 0.5, 0.5);
      expect(g[0], inInclusiveRange(110, 170));
      // 75% HLG is reference white.
      final w = apply(9, 18, 0.75, 0.75, 0.75);
      expect(w[0], inInclusiveRange(225, 255));
      expect(apply(9, 18, 1, 1, 1), [255, 255, 255]);
    });
  });

  group('container', () {
    test('single item with clap, irot, imir in ipma order', () {
      // 4x3 picture, pixel (x, y) has R = 10x, G = 10y.
      final pic = _gbr(4, 3, (x, y, c) => [10 * x, 10 * y, 0][c]);
      final bytes = _heif(
        [
          HeifTestItem(1, 'hvc1', [1, 2, 3], props: [0x81, 2, 3, 4, 5]),
        ],
        [
          _hvcC(),
          _full('ispe', 0, 0, [..._u32(4), ..._u32(3)]),
          // clap: 3x2 centered (offset -0.5, +0.5) -> left 0, top 1.
          _box('clap', [
            ..._u32(3),
            ..._u32(1),
            ..._u32(2),
            ..._u32(1),
            ..._u32(-1 & 0xffffffff),
            ..._u32(2),
            ..._u32(1),
            ..._u32(2),
          ]),
          _box('irot', [1]),
          _box('imir', [1]), // left/right
        ],
      );
      final s = _decodeFake(bytes, (sample) {
        expect(sample, [1, 2, 3]);
        return pic;
      });
      // Crop: x 0..2, y 1..2 (3x2). Rotate CCW -> 2x3 where (x, y) comes
      // from crop (2 - y, x). Then mirror left/right: (x, y) <- (1 - x, y).
      expect((s.width, s.height), (2, 3));
      expect(s.opaque, isTrue);
      for (var y = 0; y < 3; y++) {
        for (var x = 0; x < 2; x++) {
          final cx = 2 - y;
          final cy = 1 - x;
          expect(_px(s, x, y), [
            0,
            10 * (cy + 1),
            10 * cx,
            255,
          ], reason: '$x,$y');
        }
      }
    });

    test('grid with alpha auxiliary image and premultiplication', () {
      final grid = [0, 0, 0, 1, ..._u16(3), ..._u16(2)]; // 1x2, 3x2 output
      final bytes = _heif(
        [
          HeifTestItem(
            1,
            'grid',
            grid,
            refs: {
              'dimg': [2, 3],
            },
          ),
          HeifTestItem(2, 'hvc1', [2], props: [1]),
          HeifTestItem(3, 'hvc1', [3], props: [1]),
          HeifTestItem(
            4,
            'hvc1',
            [4],
            props: [1, 2],
            refs: {
              'auxl': [1],
            },
          ),
        ],
        [
          _hvcC(),
          _full('auxC', 0, 0, [
            ...'urn:mpeg:mpegB:cicp:systems:auxiliary:alpha'.codeUnits,
            0,
          ]),
        ],
      );
      final s = _decodeFake(
        bytes,
        (sample) => switch (sample.single) {
          2 => _gbr(2, 2, (_, _, c) => [200, 0, 0][c]),
          3 => _gbr(2, 2, (_, _, c) => [0, 200, 0][c]),
          _ => _mono(3, 2, 128),
        },
      );
      expect((s.width, s.height), (3, 2));
      expect(s.opaque, isFalse);
      expect(_px(s, 1, 1), [0, 0, 100, 128]);
      expect(_px(s, 2, 0), [0, 100, 0, 128]);
    });

    test('iovl composites layers over the fill colour', () {
      final iovl = [
        0, 0, //
        ..._u16(0), ..._u16(0), ..._u16(0xffff), ..._u16(0xffff), // blue
        ..._u16(4), ..._u16(3),
        ..._u16(1), ..._u16(1), // layer 2 at (1, 1)
        ..._u16(0xffff), ..._u16(0), // layer 3 at (-1, 0)
      ];
      final bytes = _heif(
        [
          HeifTestItem(
            1,
            'iovl',
            iovl,
            refs: {
              'dimg': [2, 3],
            },
          ),
          HeifTestItem(2, 'hvc1', [2], props: [1]),
          HeifTestItem(3, 'hvc1', [3], props: [1]),
        ],
        [_hvcC()],
      );
      final s = _decodeFake(
        bytes,
        (sample) => sample.single == 2
            ? _gbr(2, 2, (_, _, c) => [255, 0, 0][c])
            : _gbr(2, 1, (_, _, c) => [0, 255, 0][c]),
      );
      expect((s.width, s.height), (4, 3));
      expect(_px(s, 0, 0), [0, 255, 0, 255]); // layer 3 (x = 0 of it is cut)
      expect(_px(s, 1, 0), [255, 0, 0, 255]); // fill
      expect(_px(s, 2, 2), [0, 0, 255, 255]); // layer 2
      expect(_px(s, 3, 0), [255, 0, 0, 255]);
    });

    test('tmap renders the SDR base image', () {
      final bytes = _heif(
        [
          HeifTestItem(
            1,
            'tmap',
            [0],
            refs: {
              'dimg': [2, 3],
            },
          ),
          HeifTestItem(2, 'hvc1', [2], props: [1]),
          HeifTestItem(3, 'hvc1', [3], props: [1]),
        ],
        [_hvcC()],
      );
      final s = _decodeFake(bytes, (sample) {
        expect(sample.single, 2);
        return _gbr(1, 1, (_, _, c) => [1, 2, 3][c]);
      });
      expect(_px(s, 0, 0), [3, 2, 1, 255]);
    });

    test('errors start with the path', () {
      expect(
        () => HeifDecoder.decode(Uint8List.fromList([1, 2, 3]), 'x/a.heic'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            startsWith('x/a.heic: '),
          ),
        ),
      );
      final noFtyp = Uint8List.fromList(_box('free', [0, 0]));
      expect(
        () => HeifDecoder.decode(noFtyp, 'b.avif'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            'b.avif: not a HEIF file (missing ftyp box)',
          ),
        ),
      );
    });
  });

  group('real files', () {
    Uint8List read(String name) => File('$_fixtures/$name').readAsBytesSync();

    test('sips HEIC structure', () {
      final f = HeifFile.parse(
        File('$_fixtures/sips_rgb.heic').readAsBytesSync(),
      );
      expect(f.primary.type, 'hvc1');
      final hvcC = f.primary.property<HvcCProperty>()!;
      expect(hvcC.nalLengthSize, 4);
      expect(hvcC.parameterSets.map((n) => n[0] >> 1 & 63), [32, 33, 34]);
      expect(f.itemData(f.primary), isNotEmpty);
      final alpha = HeifFile.parse(read('sips_rgba.heic'));
      expect(
        alpha.items.values.where((i) => i.refs['auxl'] != null),
        hasLength(1),
      );
    });

    test('grid structure', () {
      for (final name in ['sips_grid.heic', 'avif_grid.avif']) {
        final f = HeifFile.parse(read(name));
        expect(f.primary.type, 'grid', reason: name);
        expect(f.primary.refs['dimg'], hasLength(greaterThan(1)));
      }
    });

    test('avif structure', () {
      final f = HeifFile.parse(read('avif_xform.avif'));
      expect(f.primary.type, 'av01');
      expect(f.primary.property<ClapProperty>(), isNotNull);
      expect(f.primary.property<IrotProperty>()!.quarterTurns, 1);
      expect(f.primary.property<Av1CProperty>(), isNotNull);
    });

    test('clap/irot/imir match ffmpeg on avif_xform.avif', () {
      final base = img.decodePng(read('xform_base_ffmpeg.png'))!;
      final ref = img.decodePng(read('ref_avif_xform_ffmpeg.png'))!;
      // The file signals BT.601 full range (colr nclx), so feed the
      // decoder output in that matrix.
      final pic = _gbr(base.width, base.height, (x, y, c) {
        final p = base.getPixel(x, y);
        final r = p.r.toDouble();
        final g = p.g.toDouble();
        final b = p.b.toDouble();
        final luma = 0.299 * r + 0.587 * g + 0.114 * b;
        final v = switch (c) {
          1 => luma,
          2 => (b - luma) / 1.772 + 128,
          _ => (r - luma) / 1.402 + 128,
        };
        return v.round().clamp(0, 255);
      });
      final file = HeifFile.parse(read('avif_xform.avif'));
      final colorData = file.itemData(file.primary);
      final s = HeifDecoder.decodeWith(
        read('avif_xform.avif'),
        'x.avif',
        hevc: (_, _, _) => throw StateError('no hevc'),
        // Alpha plane: opaque, so only the colour transform is compared.
        av1: (_, sample) => _same(sample, colorData) ? pic : _mono(64, 48, 255),
      );
      expect((s.width, s.height), (ref.width, ref.height));
      var maxDiff = 0;
      for (final p in ref) {
        final o = (p.y * s.width + p.x) * 4;
        maxDiff = math.max(maxDiff, (s.bgra[o + 2] - p.r.toInt()).abs());
        maxDiff = math.max(maxDiff, (s.bgra[o + 1] - p.g.toInt()).abs());
      }
      expect(maxDiff, lessThan(3));
    });

    for (final name in [
      'sips_rgb.heic',
      'sips_rgba.heic',
      'sips_grid.heic',
      'avif420.avif',
      'avif444_alpha.avif',
      'avif_grid.avif',
      'avif_mono10.avif',
    ]) {
      test('$name matches the sips reference', () {
        final BitmapSource s;
        try {
          s = HeifDecoder.decode(read(name), name);
        } on FormatException catch (e) {
          if (e.message.contains('codec not available')) {
            markTestSkipped('codec not implemented yet');
            return;
          }
          rethrow;
        }
        final base = name.substring(0, name.lastIndexOf('.'));
        final ref = img.decodePng(read('ref_$base.png'))!;
        expect((s.width, s.height), (ref.width, ref.height));
        final (mean, maxDiff) = _compare(s, ref);
        expect(mean, lessThan(2.0), reason: 'mean abs diff');
        expect(maxDiff, lessThan(40), reason: 'max diff');
      });
    }
  });

  test('rejects images too large to decode', () {
    final bytes = File('$_fixtures/sips_rgb.heic').readAsBytesSync();
    // Patch the ispe box to 20000x20000.
    final at = String.fromCharCodes(bytes).indexOf('ispe');
    final data = ByteData.sublistView(bytes);
    data.setUint32(at + 8, 20000);
    data.setUint32(at + 12, 20000);
    expect(
      () => HeifDecoder.decode(bytes, 'big.heic'),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('too large'),
        ),
      ),
    );
  });

  test('maps unexpected decoder errors to FormatException', () {
    expect(
      () => HeifDecoder.decodeWith(
        File('$_fixtures/sips_rgb.heic').readAsBytesSync(),
        'x.heic',
        hevc: (_, _, _) => throw StateError('boom'),
        av1: (_, _) => throw StateError('boom'),
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          startsWith('x.heic: corrupt HEIF file'),
        ),
      ),
    );
  });
}
