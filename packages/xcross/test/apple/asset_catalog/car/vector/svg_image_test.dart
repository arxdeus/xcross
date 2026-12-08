// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/svg_color.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/svg_geometry.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/svg_image.dart';

SvgImage _parse(String svg, [List<String>? warnings]) => SvgImage.parse(
  Uint8List.fromList(utf8.encode(svg)),
  'icon.svg',
  onWarning: warnings?.add,
);

void main() {
  group('size', () {
    test('from width and height with units', () {
      final image = _parse(
        '<svg xmlns="http://www.w3.org/2000/svg" width="1in" height="72pt"/>',
      );
      expect(image.width, 96);
      expect(image.height, 96);
    });

    test('from the viewBox when width/height are missing or %', () {
      final image = _parse(
        '<svg xmlns="http://www.w3.org/2000/svg" width="100%" '
        'viewBox="0 0 24 12"/>',
      );
      expect((image.width, image.height), (24.0, 12.0));
    });

    test('keeps the viewBox aspect for one given side', () {
      final image = _parse(
        '<svg xmlns="http://www.w3.org/2000/svg" width="48" '
        'viewBox="0 0 24 12"/>',
      );
      expect((image.width, image.height), (48.0, 24.0));
    });

    test('rejects documents without a size', () {
      expect(
        () => _parse('<svg xmlns="http://www.w3.org/2000/svg"/>'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            startsWith('icon.svg: '),
          ),
        ),
      );
    });

    test('rejects malformed XML and non-SVG roots', () {
      expect(() => _parse('<svg'), throwsFormatException);
      expect(() => _parse('<html/>'), throwsFormatException);
    });
  });

  test('warns once per unsupported feature', () {
    final warnings = <String>[];
    _parse('''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">
  <defs><pattern id="p"/><filter id="f"><feTurbulence/></filter></defs>
  <text>a</text><text>b</text>
  <rect width="1" height="1" filter="url(#f)" fill="url(#p)"/>
  <rect width="1" height="1" style="mask:url(#m)"/>
  <image href="logo.png"/>
</svg>''', warnings);
    expect(warnings, [
      'icon.svg: the filter primitive <feTurbulence> is not supported, it is left out',
      'icon.svg: <text> is not supported, it is left out',
      'icon.svg: filter on a shape (as in Xcode, the shape is not drawn) is not supported, it is left out',
      'icon.svg: <image> referencing an external file is not supported, it is left out',
    ]);
  });

  group('path data', () {
    test('compact numbers and implicit commands', () {
      expect(
        svgParsePathData('M1.5.5l1-1 2,2H0V3z').toString(),
        'M1.5,0.5 L2.5,-0.5 L4.5,1.5 L0,1.5 L0,3 Z',
      );
      expect(svgParsePathData('m1 1 2 0 0 2').toString(), 'M1,1 L3,1 L3,3');
    });

    test('arc flags without separators', () {
      final path = svgParsePathData('M0 0a5 5 0 1010 0');
      expect(path.toString(), startsWith('M0,0 C'));
      expect(path.currentX, closeTo(10, 1e-9));
      final box = path.bounds!;
      expect(box.y1 - box.y0, closeTo(5, 0.5));
    });

    test('stops at the first error, keeping what came before', () {
      expect(svgParsePathData('M0 0 L1 1 L2').toString(), 'M0,0 L1,1');
      expect(svgParsePathData('L1 1').isEmpty, isTrue);
    });

    test('smooth curves reflect the previous control point', () {
      expect(
        svgParsePathData('M0 0C0 1 1 1 1 0S2 -1 2 0').toString(),
        'M0,0 C0,1 1,1 1,0 C1,-1 2,-1 2,0',
      );
    });
  });

  test('colors', () {
    final red = svgParseColor('#f00')!;
    expect((red.red, red.green, red.blue, red.alpha), (1.0, 0.0, 0.0, 1.0));
    expect(svgParseColor('#0000ff80')!.alpha, closeTo(128 / 255, 1e-9));
    expect(svgParseColor('rgb(100%, 0%, 0%)')!.red, 1);
    expect(svgParseColor('rgb(0 128 0 / 50%)')!.alpha, 0.5);
    expect(svgParseColor('rebeccapurple')!.blue, closeTo(0x99 / 255, 1e-9));
    final hsl = svgParseColor('hsl(120, 100%, 50%)')!;
    expect((hsl.red, hsl.green, hsl.blue), (0.0, 1.0, 0.0));
    expect(svgParseColor('transparent')!.alpha, 0);
    expect(svgParseColor('currentColor'), isNull);
    expect(svgParseColor('#12'), isNull);
  });

  test('transforms', () {
    final m = svgParseTransform('translate(10 20) scale(2)');
    expect(m.apply(1, 1), (12.0, 22.0));
    final r = svgParseTransform('rotate(90, 5, 5)');
    final (x, y) = r.apply(10, 5);
    expect(x, closeTo(5, 1e-9));
    expect(y, closeTo(10, 1e-9));
    final skew = svgParseTransform('skewX(45)');
    expect(skew.apply(0, 1).$1, closeTo(1, 1e-9));
    expect(svgParseTransform('matrix(1 2)').a, 1);
  });

  group('matches rsvg-convert', () {
    const dir = 'test/apple/asset_catalog/car/fixtures/svg';
    for (final name in [
      'shapes',
      'icon',
      'css',
      'markers',
      'effects',
      'misc',
    ]) {
      test(name, () {
        final svg = File('$dir/$name.svg').readAsBytesSync();
        final bitmap = SvgImage.parse(
          svg,
          '$name.svg',
          specFilters: true,
        ).rasterize(2);
        final d = _compare(bitmap, '$dir/$name@2x.png', name);
        // Gradients follow actool, not rsvg's sRGB blending (see below).
        expect(d.mean, lessThan(name == 'shapes' ? 4 : 3));
        expect(d.bad, lessThan(0.01));
      });
    }
  });

  // Real-world icons and tool exports against what actool (CoreSVG) renders.
  // Only documents within CoreSVG's feature set: it ignores markers, filters,
  // spreadMethod and most CSS, where we follow the spec (see rsvg group).
  test('gradients blend like CoreSVG (Generic RGB, gamma 1.8)', () {
    // Pixels at x = 0, 64, 128, 192 of 256-wide ramps rendered by actool.
    List<int> ramp(String stops) {
      final bitmap = SvgImage.parse(
        utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg" width="256" height="1"> '
          '<linearGradient id="g" x2="256" gradientUnits="userSpaceOnUse">'
          '$stops</linearGradient>'
          '<rect width="256" height="1" fill="url(#g)"/></svg>',
        ),
        'ramp.svg',
      ).rasterize(1);
      return [
        for (final x in [0, 64, 128, 192])
          for (final c in [2, 1, 0]) bitmap.bgra[x * 4 + c],
      ];
    }

    void near(List<int> actual, List<int> expected) {
      for (var i = 0; i < expected.length; i++) {
        expect(
          (actual[i] - expected[i]).abs(),
          lessThanOrEqualTo(2),
          reason: '$actual vs $expected',
        );
      }
    }

    near(
      ramp('<stop stop-color="#000"/><stop offset="1" stop-color="#fff"/>'),
      [1, 1, 1, 82, 82, 82, 147, 147, 147, 204, 204, 204],
    );
    near(
      ramp('<stop stop-color="#f00"/><stop offset="1" stop-color="#0f0"/>'),
      [255, 38, 1, 209, 86, 3, 160, 145, 2, 103, 199, 3],
    );
  });

  group('hostile input fails as FormatException', () {
    Matcher fails(String text) => throwsA(
      isA<FormatException>().having(
        (e) => e.message,
        'message',
        allOf(startsWith('icon.svg: '), contains(text)),
      ),
    );

    test('oversized documents and renders', () {
      expect(
        () => _parse(
          '<svg xmlns="http://www.w3.org/2000/svg" '
          'width="1000000000" height="1"/>',
        ),
        fails('larger than'),
      );
      expect(
        () => _parse(
          '<svg xmlns="http://www.w3.org/2000/svg" '
          'width="1e300" height="1"/>',
        ),
        fails('larger than'),
      );
      final big = _parse(
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'width="10000" height="10000"/>',
      );
      expect(() => big.rasterize(3), fails('pixel limit'));
    });

    test('deep nesting', () {
      expect(
        () => _parse(
          '<svg xmlns="http://www.w3.org/2000/svg" width="1" '
          'height="1">${'<g>' * 100000}${'</g>' * 100000}</svg>',
        ),
        fails('nested'),
      );
    });

    test('exponential <use> fan-out', () {
      final b = StringBuffer(
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'width="4" height="4"><defs><rect id="l0" width="1" height="1"/>',
      );
      for (var i = 1; i <= 23; i++) {
        b.write(
          '<g id="l$i"><use href="#l${i - 1}"/> '
          '<use href="#l${i - 1}"/></g>',
        );
      }
      b.write('</defs><use href="#l23"/></svg>');
      final watch = Stopwatch()..start();
      expect(() => _parse('$b').rasterize(1), fails('fan-out'));
      expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
    });

    test('dash patterns far finer than the path', () {
      final watch = Stopwatch()..start();
      final bitmap = _parse(
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'width="16" height="16" viewBox="0 0 100000 100000"> '
        '<path d="M0 50000H100000" stroke="red" stroke-width="5000" '
        'stroke-dasharray="0.000001"/></svg>',
      ).rasterize(1);
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      expect(bitmap.bgra[(8 * 16 + 8) * 4 + 3], greaterThan(0));
    });
  });

  test('filters behave like CoreSVG unless specFilters', () {
    // actool draws filtered groups unfiltered and drops filtered shapes,
    // whatever the filter (blur, drop shadow, offset, missing reference).
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="64" height="16">
  <filter id="f"><feGaussianBlur stdDeviation="2"/></filter>
  <g filter="url(#f)"><rect x="24" width="16" height="16"/></g>
  <rect width="8" height="16" filter="url(#f)"/>
  <g filter="url(#missing)"><rect x="48" width="8" height="16"/></g>
</svg>''';
    int alpha(BitmapSource b, int x) => b.bgra[(8 * b.width + x) * 4 + 3];
    final actool = SvgImage.parse(utf8.encode(svg), 'f.svg').rasterize(1);
    expect(
      [
        for (final x in [4, 22, 30, 50]) alpha(actool, x),
      ],
      [0, 0, 255, 255],
    );
    final spec = SvgImage.parse(
      utf8.encode(svg),
      'f.svg',
      specFilters: true,
    ).rasterize(1);
    expect(alpha(spec, 4), greaterThan(0));
    expect(alpha(spec, 22), greaterThan(0));
    expect(alpha(spec, 50), 0);
  });

  group('matches actool', () {
    const dir = 'test/apple/asset_catalog/car/fixtures/svg/actool';
    for (final (name, mean) in [
      ('feather-anchor', 0.5),
      ('feather-globe', 0.5),
      ('hero-finger-print', 0.5),
      ('hero-academic-cap', 0.5),
      ('ms-settings', 0.5),
      ('ms-home', 0.5),
      ('illustrator-logo', 1.0),
      ('inkscape-badge', 1.0),
      ('figma-card', 1.0),
    ]) {
      test(name, () {
        final svg = SvgImage.parse(
          File('$dir/$name.svg').readAsBytesSync(),
          '$name.svg',
        );
        for (final scale in [1, 2, 3]) {
          final d = _compare(
            svg.rasterize(scale.toDouble()),
            '$dir/$name@${scale}x.png',
            '$name@${scale}x',
          );
          expect(d.mean, lessThan(mean), reason: '$name@${scale}x');
          expect(d.bad, lessThan(0.005), reason: '$name@${scale}x');
        }
      });
    }
  });
}

/// Mean per-channel difference and the share of pixels off by more than 64
/// between [bitmap] and the premultiplied PNG at [path].
({double mean, double bad}) _compare(
  BitmapSource bitmap,
  String path,
  String label,
) {
  final ref = img
      .decodePng(File(path).readAsBytesSync())!
      .convert(numChannels: 4);
  expect((bitmap.width, bitmap.height), (ref.width, ref.height));
  var sum = 0;
  var bad = 0;
  var maximum = 0;
  for (var y = 0; y < ref.height; y++) {
    for (var x = 0; x < ref.width; x++) {
      final p = ref.getPixel(x, y);
      final a = p.a.toInt();
      final i = (y * ref.width + x) * 4;
      final expected = [
        p.b.toInt() * a ~/ 255,
        p.g.toInt() * a ~/ 255,
        p.r.toInt() * a ~/ 255,
        a,
      ];
      var worst = 0;
      for (var c = 0; c < 4; c++) {
        final d = (bitmap.bgra[i + c] - expected[c]).abs();
        sum += d;
        if (d > worst) worst = d;
      }
      if (worst > 64) bad++;
      if (worst > maximum) maximum = worst;
    }
  }
  final pixels = ref.width * ref.height;
  final mean = sum / (pixels * 4);
  printOnFailure('$label: mean=$mean, max=$maximum, bad=${bad / pixels}');
  return (mean: mean, bad: bad / pixels);
}
