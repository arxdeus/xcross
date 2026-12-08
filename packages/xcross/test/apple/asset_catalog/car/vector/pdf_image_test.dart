// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/pdf_image.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/pdf_objects.dart';

const _fixtures = 'test/apple/asset_catalog/car/fixtures/pdf';

/// Builds a PDF from object bodies (object i+1 = bodies[i]) with a correct
/// classic xref table.
Uint8List _pdf(List<String> bodies, {String trailerExtra = ''}) {
  final out = BytesBuilder()..add(latin1.encode('%PDF-1.4\n'));
  final offsets = <int>[];
  for (var i = 0; i < bodies.length; i++) {
    offsets.add(out.length);
    out.add(latin1.encode('${i + 1} 0 obj\n${bodies[i]}\nendobj\n'));
  }
  final xref = out.length;
  final sb = StringBuffer('xref\n0 ${bodies.length + 1}\n')
    ..write('0000000000 65535 f \n');
  for (final o in offsets) {
    sb.write('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  sb.write(
    'trailer\n<< /Size ${bodies.length + 1} /Root 1 0 R $trailerExtra >>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  out.add(latin1.encode(sb.toString()));
  return out.takeBytes();
}

String _stream(String content, [String extra = '']) =>
    '<< /Length ${content.length} $extra >>\nstream\n$content\nendstream';

Uint8List _page(
  String content, {
  String pageExtra = '/MediaBox [0 0 10 10]',
  String resources = '<< >>',
}) => _pdf([
  '<< /Type /Catalog /Pages 2 0 R >>',
  '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
  [
    '<< /Type /Page /Parent 2 0 R $pageExtra /Contents 4 0 R ',
    '/Resources $resources >>',
  ].join(),
  _stream(content),
]);

PdfImage _parse(Uint8List bytes, [List<String>? warnings]) =>
    PdfImage.parse(bytes, 'icon.pdf', onWarning: warnings?.add);

/// Straight RGBA of pixel (x, y).
List<int> _px(BitmapSource b, int x, int y) {
  final o = (y * b.width + x) * 4;
  final a = b.bgra[o + 3];
  int un(int v) => a == 0 ? 0 : (v * 255 / a).round();
  return [un(b.bgra[o + 2]), un(b.bgra[o + 1]), un(b.bgra[o]), a];
}

/// Mean absolute difference (0..255) of both images composited on white.
double _diff(BitmapSource b, img.Image ref) {
  expect(b.width, ref.width);
  expect(b.height, ref.height);
  var sum = 0.0;
  for (var y = 0; y < b.height; y++) {
    for (var x = 0; x < b.width; x++) {
      final o = (y * b.width + x) * 4;
      final a = b.bgra[o + 3];
      final p = ref.getPixel(x, y);
      final ra = p.aNormalized;
      final ours = [b.bgra[o + 2], b.bgra[o + 1], b.bgra[o]];
      final theirs = [p.r, p.g, p.b];
      for (var c = 0; c < 3; c++) {
        final v1 = ours[c] + (255 - a);
        final v2 = theirs[c] * ra + 255 * (1 - ra);
        sum += (v1 - v2).abs();
      }
    }
  }
  return sum / (b.width * b.height * 3);
}

void main() {
  group('document', () {
    test('rejects non-PDF data', () {
      expect(
        () => _parse(Uint8List.fromList(utf8.encode('hello'))),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            startsWith('icon.pdf:'),
          ),
        ),
      );
    });

    test('rejects encrypted files', () {
      final bytes = _pdf([
        '<< /Type /Catalog /Pages 2 0 R >>',
        '<< /Type /Pages /Kids [] /Count 0 >>',
        '<< /Filter /Standard >>',
      ], trailerExtra: '/Encrypt 3 0 R');
      expect(() => _parse(bytes), throwsFormatException);
    });

    test('rejects a file without pages', () {
      final bytes = _pdf([
        '<< /Type /Catalog /Pages 2 0 R >>',
        '<< /Type /Pages /Kids [] /Count 0 >>',
      ]);
      expect(() => _parse(bytes), throwsFormatException);
    });

    test('size from MediaBox, CropBox and inherited Rotate', () {
      final bytes = _pdf([
        '<< /Type /Catalog /Pages 2 0 R >>',
        [
          '<< /Type /Pages /Kids [3 0 R] /Count 1 /Rotate 90 ',
          '/MediaBox [0 0 200 100] >>',
        ].join(),
        [
          '<< /Type /Page /Parent 2 0 R /CropBox [10 10 110 60] ',
          '/Contents 4 0 R >>',
        ].join(),
        _stream(''),
      ]);
      final image = _parse(bytes);
      expect(image.width, 50);
      expect(image.height, 100);
    });

    test('recovers from a broken xref table', () {
      final good = _page('', pageExtra: '/MediaBox [0 0 30 20]');
      final text = latin1.decode(good);
      final broken = text.replaceFirst(
        RegExp(r'startxref\n\d+'),
        'startxref\n99999',
      );
      final image = _parse(Uint8List.fromList(latin1.encode(broken)));
      expect(image.width, 30);
      expect(image.height, 20);
    });

    test('reads xref streams and object streams', () {
      // Objects 1-3 live in object stream 4; xref stream is object 5.
      const objs = [
        '<< /Type /Catalog /Pages 2 0 R >>',
        '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 40 30] >>',
      ];
      final header = StringBuffer();
      final body = StringBuffer();
      for (var i = 0; i < objs.length; i++) {
        header.write('${i + 1} ${body.length} ');
        body.write('${objs[i]} ');
      }
      final osData = '$header$body';
      final first = header.length;
      final out = BytesBuilder()..add(latin1.encode('%PDF-1.5\n'));
      final os = out.length;
      out.add(
        latin1.encode(
          '4 0 obj\n<< /Type /ObjStm /N 3 /First $first '
          '/Length ${osData.length} >>\nstream\n$osData\nendstream\nendobj\n',
        ),
      );
      final xs = out.length;
      final rows = <int>[
        ...[0, 0, 0, 0],
        for (var i = 0; i < 3; i++) ...[2, 0, 4, i],
        ...[1, os >> 8, os & 0xff, 0],
        ...[1, xs >> 8, xs & 0xff, 0],
      ];
      // W [1 2 1]: type, 2-byte field, 1-byte field.
      final data = Uint8List.fromList(rows);
      final hex = data.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      out.add(
        latin1.encode(
          '5 0 obj\n<< /Type /XRef /Size 6 /W [1 2 1] /Root 1 0 R '
          '/Filter /ASCIIHexDecode /Length ${hex.length + 1} >>\n'
          'stream\n$hex>\nendstream\nendobj\nstartxref\n$xs\n%%EOF\n',
        ),
      );
      final image = _parse(out.takeBytes());
      expect(image.width, 40);
      expect(image.height, 30);
    });

    test('reports skipped features once each', () {
      final warnings = <String>[];
      _parse(
        _page(
          'BT /F1 12 Tf (a) Tj ET BT (b) Tj ET /G gs',
          resources: '<< /ExtGState << /G << /BM /Bogus >> >> >>',
        ),
        warnings,
      );
      expect(warnings, hasLength(2));
      expect(warnings.every((w) => w.startsWith('icon.pdf:')), isTrue);
      expect(warnings.first, contains('missing font /F1'));
      expect(warnings.last, contains('blend mode /Bogus'));
    });
  });

  group('filters', () {
    test('ASCII85 and RunLength', () {
      expect(
        latin1.decode(ascii85Decode(latin1.encode('87cURD]i,"Ebo80~>'))),
        'Hello World!',
      );
      expect(runLengthDecode(Uint8List.fromList([2, 1, 2, 3, 254, 9, 128])), [
        1,
        2,
        3,
        9,
        9,
        9,
      ]);
    });

    test('LZW', () {
      // Classic example from the PDF reference: 45 45 45 45 45 65 45 45 45 66
      final encoded = Uint8List.fromList([
        0x80,
        0x0B,
        0x60,
        0x50,
        0x22,
        0x0C,
        0x0C,
        0x85,
        0x01,
      ]);
      expect(lzwDecode(encoded, 1), [45, 45, 45, 45, 45, 65, 45, 45, 45, 66]);
    });

    test('Flate with PNG predictor', () {
      final rows = Uint8List.fromList([2, 1, 2, 2, 1, 1]);
      final z = Uint8List.fromList(ZLibCodec().encode(rows));
      final doc = PdfDocument.open(
        _pdf([
          '<< /Type /Catalog >>',
          [
            '<< /Length ${z.length} /Filter /FlateDecode ',
            '/DecodeParms << /Predictor 12 /Columns 2 >> >>\nstream\n',
            '${latin1.decode(z)}\nendstream',
          ].join(),
        ]),
        'x.pdf',
      );
      final s = doc.getObject(2)! as PdfStream;
      expect(doc.decodeStream(s).$1, [1, 2, 2, 3]);
    });
  });

  group('render', () {
    test('fills a rect with y flipped', () {
      final b = _parse(_page('1 0 0 rg 0 5 10 5 re f')).rasterize(1);
      expect(b.width, 10);
      expect(_px(b, 5, 2), [255, 0, 0, 255]);
      expect(_px(b, 5, 7)[3], 0);
    });

    test('rotate 90 maps the page top to the right edge', () {
      final b = _parse(
        _page(
          '0 0 1 rg 0 5 10 5 re f',
          pageExtra: '/MediaBox [0 0 10 10] /Rotate 90',
        ),
      ).rasterize(1);
      expect(_px(b, 7, 5), [0, 0, 255, 255]);
      expect(_px(b, 2, 5)[3], 0);
    });

    test('CMYK, alpha via ExtGState, clipping', () {
      final b = _parse(
        _page(
          '/A gs 0 1 1 0 k 0 0 10 10 re f',
          resources: '<< /ExtGState << /A << /ca 0.5 >> >> >>',
        ),
      ).rasterize(1);
      final p = _px(b, 5, 5);
      expect(p[0], closeTo(255, 2));
      expect(p[1], closeTo(0, 2));
      expect(p[3], closeTo(128, 2));

      final c = _parse(
        _page('0 0 5 10 re W n 0 g 0 0 10 10 re f'),
      ).rasterize(1);
      expect(_px(c, 2, 5)[3], 255);
      expect(_px(c, 7, 5)[3], 0);
    });

    test('axial shading with a stitching function', () {
      final b = _parse(
        _page(
          '/S sh',
          resources:
              '<< /Shading << /S << /ShadingType 2 /ColorSpace /DeviceRGB '
              '/Coords [0 0 10 0] /Extend [true true] /Function << '
              '/FunctionType 2 /Domain [0 1] /C0 [1 0 0] /C1 [0 0 1] /N 1 '
              '>> >> >> >>',
        ),
      ).rasterize(1);
      expect(_px(b, 0, 5)[0], greaterThan(200));
      expect(_px(b, 9, 5)[2], greaterThan(200));
    });

    test('Separation with a PostScript tint transform', () {
      // Tint t -> RGB (t, 0, 1 - t).
      const fn = '{ dup 0 exch 1 exch sub }';
      final b = _parse(
        _pdf([
          '<< /Type /Catalog /Pages 2 0 R >>',
          '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
          [
            '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 10 10] ',
            '/Contents 4 0 R /Resources << /ColorSpace << /CS0 ',
            '[/Separation /Spot /DeviceRGB 5 0 R] >> >> >>',
          ].join(),
          _stream('/CS0 cs 1 scn 0 0 10 10 re f'),
          _stream(fn, '/FunctionType 4 /Domain [0 1] /Range [0 1 0 1 0 1]'),
        ]),
      ).rasterize(1);
      expect(_px(b, 5, 5), [255, 0, 0, 255]);
    });

    test('multiply blend mode', () {
      final b = _parse(
        _page(
          '1 1 0 rg 0 0 10 10 re f /M gs 0 1 1 rg 0 0 10 10 re f',
          resources: '<< /ExtGState << /M << /BM /Multiply >> >> >>',
        ),
      ).rasterize(1);
      expect(_px(b, 5, 5), [0, 255, 0, 255]);
    });

    test('alpha soft mask from a group', () {
      final b = _parse(
        _pdf([
          '<< /Type /Catalog /Pages 2 0 R >>',
          '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
          [
            '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 10 10] ',
            '/Contents 4 0 R /Resources << /ExtGState << /S << /SMask ',
            '<< /S /Alpha /G 5 0 R >> >> >> >> >>',
          ].join(),
          _stream('/S gs 1 0 0 rg 0 0 10 10 re f'),
          _stream(
            '0 g 0 0 5 10 re f',
            '/Type /XObject /Subtype /Form /BBox [0 0 10 10] '
                '/Group << /S /Transparency >>',
          ),
        ]),
      ).rasterize(1);
      expect(_px(b, 2, 5), [255, 0, 0, 255]);
      expect(_px(b, 7, 5)[3], 0);
    });

    test('colored tiling pattern', () {
      final b = _parse(
        _pdf([
          '<< /Type /Catalog /Pages 2 0 R >>',
          '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
          [
            '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 10 10] ',
            '/Contents 4 0 R /Resources << /Pattern << /P 5 0 R >> >> >>',
          ].join(),
          _stream('/Pattern cs /P scn 0 0 10 10 re f'),
          _stream(
            '0 0 1 rg 0 0 1 2 re f',
            '/PatternType 1 /PaintType 1 /TilingType 1 /BBox [0 0 2 2] '
                '/XStep 2 /YStep 2 /Resources << >>',
          ),
        ]),
      ).rasterize(1);
      // Columns 0, 2, 4 ... are blue; 1, 3, ... empty.
      expect(_px(b, 4, 5), [0, 0, 255, 255]);
      expect(_px(b, 5, 5)[3], 0);
    });

    String hex(List<int> bytes) =>
        bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

    Uint8List meshPage(String dict, List<int> data) => _pdf([
      '<< /Type /Catalog /Pages 2 0 R >>',
      '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
      [
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 10 10] ',
        '/Contents 4 0 R /Resources << /Shading << /S 5 0 R >> >> >>',
      ].join(),
      _stream('/S sh'),
      _stream(
        '${hex(data)}>',
        '$dict /ColorSpace /DeviceRGB /BitsPerCoordinate 8 '
            '/BitsPerComponent 8 /BitsPerFlag 8 '
            '/Decode [0 10 0 10 0 1 0 1 0 1] /Filter /ASCIIHexDecode',
      ),
    ]);

    test('free-form triangle mesh shading (type 4)', () {
      final b = _parse(
        meshPage('/ShadingType 4', [
          ...[0, 0, 0, 255, 0, 0],
          ...[0, 255, 0, 0, 255, 0],
          ...[0, 0, 255, 0, 0, 255],
          ...[1, 255, 255, 255, 255, 255],
        ]),
      ).rasterize(1);
      final red = _px(b, 0, 9);
      expect(red[0], greaterThan(200));
      expect(red[1], lessThan(60));
      final white = _px(b, 9, 0);
      expect(white.every((v) => v > 200), isTrue);
    });

    test('Coons patch mesh shading (type 6)', () {
      const t1 = 85;
      const t2 = 170;
      final b = _parse(
        meshPage('/ShadingType 6', [
          0,
          ...[0, 0, 0, t1, 0, t2, 0, 255], // p00 p01 p02 p03
          ...[t1, 255, t2, 255, 255, 255], // p13 p23 p33
          ...[255, t2, 255, t1, 255, 0], // p32 p31 p30
          ...[t2, 0, t1, 0], // p20 p10
          ...[255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255],
        ]),
      ).rasterize(1);
      expect(_px(b, 0, 9)[0], greaterThan(200)); // c00 red
      expect(_px(b, 0, 0)[1], greaterThan(200)); // c03 green
      expect(_px(b, 9, 0)[2], greaterThan(200)); // c33 blue
      expect(_px(b, 9, 9).every((v) => v > 200), isTrue); // c30 white
    });

    test('function-based shading (type 1)', () {
      final b = _parse(
        _pdf([
          '<< /Type /Catalog /Pages 2 0 R >>',
          '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
          [
            '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 10 10] ',
            '/Contents 4 0 R /Resources << /Shading << /S 5 0 R >> >> >>',
          ].join(),
          _stream('/S sh'),
          [
            '<< /ShadingType 1 /ColorSpace /DeviceGray /Domain [0 10 0 10] ',
            '/Function 6 0 R >>',
          ].join(),
          _stream(
            '{ pop 10 div }',
            '/FunctionType 4 /Domain [0 10 0 10] /Range [0 1]',
          ),
        ]),
      ).rasterize(1);
      expect(_px(b, 0, 5)[0], lessThan(40));
      expect(_px(b, 9, 5)[0], greaterThan(210));
    });

    test('inline image', () {
      final b = _parse(
        _page(
          'q 10 0 0 10 0 0 cm BI /W 2 /H 1 /CS /RGB /BPC 8 ID '
          '\xff\x00\x00\x00\x00\xff EI Q',
        ),
      ).rasterize(1);
      expect(_px(b, 2, 5)[0], greaterThan(200));
      expect(_px(b, 7, 5)[2], greaterThan(200));
    });
  });

  group('text', () {
    // Type 3 font: /a is a full 1x1 em box, /b a lower-half box. Code 97
    // maps to /a via Differences, 98 to /b. Widths: a=1 em, b=0.5 em.
    const t3 =
        '<< /F1 << /Type /Font /Subtype /Type3 /FontBBox [0 0 1000 1000] '
        '/FontMatrix [0.001 0 0 0.001 0 0] /FirstChar 97 /LastChar 98 '
        '/Widths [1000 500] /Encoding << /Differences [97 /a /b] >> '
        '/CharProcs << /a 5 0 R /b 6 0 R >> >> >>';
    Uint8List doc(String content) => _pdf([
      '<< /Type /Catalog /Pages 2 0 R >>',
      '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
      [
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 10 10] /Contents 4 0 R ',
        '/Resources << /Font $t3 >> >>',
      ].join(),
      _stream(content),
      _stream('1000 0 0 0 1000 1000 d1 0 0 1000 1000 re f'),
      _stream('500 0 0 0 500 500 d1 0 0 500 500 re f'),
    ]);
    int alpha(BitmapSource b, int x, int y) => _px(b, x, y)[3];

    test('Type 3 glyphs advance by Widths', () {
      final b = _parse(doc('BT /F1 2 Tf 1 1 Td (ab) Tj ET')).rasterize(1);
      expect(alpha(b, 1, 7), 255); // a covers x 1..3, y 1..3 (page)
      expect(alpha(b, 2, 7), 255);
      expect(alpha(b, 3, 8), 255); // b at x 3..4, y 1..2
      expect(alpha(b, 3, 7), 0);
      expect(alpha(b, 5, 8), 0);
    });

    test('TJ adjustments, Tc, Tz and Ts', () {
      var b = _parse(doc('BT /F1 2 Tf [(a) -1000 (a)] TJ ET')).rasterize(1);
      expect(alpha(b, 3, 9), 0);
      expect(alpha(b, 4, 9), 255);
      b = _parse(doc('BT /F1 2 Tf 1 Tc (aa) Tj ET')).rasterize(1);
      expect(alpha(b, 2, 9), 0);
      expect(alpha(b, 3, 9), 255);
      b = _parse(doc('BT /F1 2 Tf 50 Tz (aa) Tj ET')).rasterize(1);
      expect(alpha(b, 1, 9), 255);
      expect(alpha(b, 2, 9), 0);
      b = _parse(doc('BT /F1 2 Tf 5 Ts (a) Tj ET')).rasterize(1);
      expect(alpha(b, 0, 9), 0);
      expect(alpha(b, 0, 4), 255);
    });

    test('TL, T*, quote operators and Tm', () {
      final b = _parse(
        doc("BT /F1 2 Tf 3 TL 0 6 Td (a) Tj (a) ' 2 0 0 2 6 6 Tm (b) Tj ET"),
      ).rasterize(1);
      expect(alpha(b, 0, 3), 255); // first line y 6..8
      expect(alpha(b, 0, 6), 255); // second line y 3..5
      expect(alpha(b, 6, 3), 255); // Tm glyph x 6..8, y 6..8
    });

    test('invisible and clip render modes', () {
      var b = _parse(doc('BT /F1 2 Tf 3 Tr (a) Tj ET')).rasterize(1);
      expect(alpha(b, 0, 9), 0);
      b = _parse(
        doc('BT /F1 4 Tf 7 Tr 1 1 Td (b) Tj ET 0 0 10 10 re f'),
      ).rasterize(1);
      // Clip to /b at x 1..3, y 1..3 (page); the glyph itself is not drawn.
      expect(alpha(b, 8, 1), 0);
      expect(alpha(b, 2, 7), 255);
      expect(alpha(b, 2, 5), 0);
      b = _parse(
        doc('BT /F1 4 Tf 4 Tr 1 1 Td (b) Tj ET 0 0 1 1 re f'),
      ).rasterize(1);
      expect(alpha(b, 0, 9), 0);
      expect(alpha(b, 2, 7), 255);
    });

    test('d1 glyph procedures ignore their color operators', () {
      final b = _parse(
        _pdf([
          '<< /Type /Catalog /Pages 2 0 R >>',
          '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
          [
            '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 10 10] ',
            '/Contents 4 0 R /Resources << /Font $t3 >> >>',
          ].join(),
          _stream('0 0 1 rg BT /F1 2 Tf (ab) Tj ET'),
          _stream('1000 0 0 0 1000 1000 d1 1 0 0 rg 0 0 1000 1000 re f'),
          _stream('0 0 d0 0 1 0 rg 0 0 500 500 re f'),
        ]),
      ).rasterize(1);
      expect(_px(b, 1, 9), [0, 0, 255, 255]);
      expect(_px(b, 2, 9), [0, 255, 0, 255]);
    });

    test('non-embedded font warns once with its name', () {
      final warnings = <String>[];
      _parse(
        _page(
          'BT /F1 12 Tf (x) Tj ET',
          resources:
              '<< /Font << /F1 << /Type /Font /Subtype /Type1 '
              '/BaseFont /Helvetica >> >> >>',
        ),
        warnings,
      ).rasterize(1);
      expect(warnings.where((w) => w.contains('Helvetica')), hasLength(1));
    });
  });

  group('hostile input', () {
    test('page and render size limits', () {
      expect(
        () => _parse(_page('', pageExtra: '/MediaBox [0 0 20000 10]')),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('too large'),
          ),
        ),
      );
      final big = _parse(_page('', pageExtra: '/MediaBox [0 0 9000 9000]'));
      expect(() => big.rasterize(1), throwsFormatException);
    });

    test('exponential self-referencing forms stop with a warning', () {
      const body = '0 0 1 1 re f /X Do /X Do /X Do /X Do';
      final warnings = <String>[];
      final sw = Stopwatch()..start();
      _parse(
        _pdf([
          '<< /Type /Catalog /Pages 2 0 R >>',
          '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
          [
            '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 10 10] ',
            '/Contents 4 0 R /Resources << /XObject << /X 5 0 R >> >> >>',
          ].join(),
          _stream('/X Do'),
          _stream(
            body,
            '/Type /XObject /Subtype /Form /BBox [0 0 10 10] '
            '/Resources << /XObject << /X 5 0 R >> >>',
          ),
        ]),
        warnings,
      ).rasterize(1);
      expect(sw.elapsed, lessThan(const Duration(seconds: 20)));
      expect(warnings.join(), contains('content beyond'));
    });

    test('deeply nested arrays do not overflow the stack', () {
      final b = _parse(
        _page('0 0 m ${'[' * 100000} 0 0 10 10 re f'),
      ).rasterize(1);
      expect(b.width, 10);
    });

    test('Flate decompression bombs are rejected', () {
      final bomb = ZLibCodec(level: 9).encode(Uint8List(200 << 20));
      final content = latin1.decode(bomb);
      expect(
        () => _parse(
          _pdf([
            '<< /Type /Catalog /Pages 2 0 R >>',
            '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
            '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 10 10] /Contents 4 0 R >>',
            _stream(content, '/Filter /FlateDecode'),
          ]),
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            allOf(startsWith('icon.pdf:'), contains('MiB')),
          ),
        ),
      );
    });

    test('non-finite coordinates are harmless', () {
      _parse(
        _page(
          '0 0 m 1e400 5 l 3 4 l f 1e308 0 0 1e308 0 0 cm 0 0 1 1 re f '
          '1e300 w 0 0 m 5 5 l S',
        ),
      ).rasterize(1);
    });
  });

  group('fixtures vs rsvg-convert and sips', () {
    for (final (name, scale) in [
      ('shapes', 4.0),
      ('gradient', 4.0),
      ('image', 1.0),
      ('fax_g4', 200.0 / 48),
      ('fax_g3_1d', 1.0),
      ('fax_g3_2d', 1.0),
      ('text_truetype', 256 / 48),
      // sips color-manages DeviceRGB green (#080 -> #3b8624).
      ('text_cid', 256 / 48),
      ('text_macroman', 256 / 792),
    ]) {
      test(name, () {
        final image = _parse(File('$_fixtures/$name.pdf').readAsBytesSync());
        final b = image.rasterize(scale);
        final refName = name.startsWith('fax') ? 'fax' : name;
        final ref = img.decodePng(
          File('$_fixtures/${refName}_ref.png').readAsBytesSync(),
        )!;
        final warnings = <String>[];
        _parse(File('$_fixtures/$name.pdf').readAsBytesSync(), warnings);
        expect(warnings, isEmpty);
        final d = _diff(b, ref);
        printOnFailure('$name diff $d');
        expect(d, lessThan(name == 'text_cid' ? 7 : 4));
      });
    }
  });
}
