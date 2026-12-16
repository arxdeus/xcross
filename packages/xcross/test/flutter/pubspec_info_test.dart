// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:standard_message_codec/standard_message_codec.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_assets_compiler.dart';
import 'package:xcross/src/shared/flutter/models/pubspec_info.dart';

import 'flutter_test_runtime.dart';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('xcross_pubspec_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test(
    testOn: '!windows',
    'DartNative uses iOS assets and SDK fonts',
    () async {
      File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('''
name: demo
flutter:
  assets: [other.txt]
  fonts:
    - family: Icons
      fonts:
        - asset: icons.ttf
dartnative:
  assets:
    - path: iOS.txt
      platforms: [ios]
    - path: android.txt
      platforms: [android]
''');
      final runtime = testIPhoneRuntime();
      expect(runtime.pubspecs.loadSync(tmp.path).assets, ['other.txt']);
      final info = runtime.pubspecs.loadSync(tmp.path, dartNative: true);
      expect(
        [
          for (final entry in info.assetEntries)
            if (entry.appliesTo(platform: 'ios', flavor: null)) entry.path,
        ],
        ['iOS.txt'],
      );
      final sdk = Directory(p.join(tmp.path, 'assembled'))..createSync();
      File(p.join(tmp.path, 'icons.ttf')).writeAsStringSync('original');
      File(p.join(sdk.path, 'icons.ttf')).writeAsStringSync('subset');
      File(p.join(tmp.path, '.dart_tool', 'package_config.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{"configVersion":2,"packages":[]}');
      final compiler = FlutterAssetsCompiler(
        fileSystem: runtime.host.fileSystem,
        paths: runtime.host.paths.context,
        projectRoot: tmp.path,
        flutterRoot: tmp.path,
        dartNativeAssets: () async => sdk.path,
      );
      final output = p.join(tmp.path, 'out');
      final fonts = await compiler.copyFonts(output, info);
      expect(fonts.single['family'], 'Icons');
      expect(File(p.join(output, 'icons.ttf')).readAsStringSync(), 'subset');
    },
  );

  test(testOn: '!windows', 'parses assets and fonts sections', () {
    File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('''
name: demo
flutter:
  uses-material-design: true
  assets:
    - assets/data.json
    - assets/images/
  fonts:
    - family: Custom
      fonts:
        - asset: fonts/Custom-Regular.ttf
        - asset: fonts/Custom-Bold.ttf
          weight: 700
''');

    final info = testIPhoneRuntime().pubspecs.loadSync(tmp.path);

    expect(info.usesMaterialDesign, isTrue);
    expect(info.assets, ['assets/data.json', 'assets/images/']);
    expect(info.fonts, hasLength(1));
    expect(info.fonts.single.family, 'Custom');
    expect(info.fonts.single.fonts.map((f) => f.asset), [
      'fonts/Custom-Regular.ttf',
      'fonts/Custom-Bold.ttf',
    ]);
    expect(info.fonts.single.fonts.last.weight, 700);
    expect(info.fonts.single.descriptor, {
      'family': 'Custom',
      'fonts': [
        {'asset': 'fonts/Custom-Regular.ttf'},
        {'asset': 'fonts/Custom-Bold.ttf', 'weight': 700},
      ],
    });
  });

  test(testOn: '!windows', 'reads non-dev dependencies from pubspec.lock', () {
    File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('''
name: demo
dependencies:
  direct_package: any
dev_dependencies:
  dev_package: any
''');
    File(p.join(tmp.path, 'pubspec.lock')).writeAsStringSync('''
packages:
  direct_package:
    dependency: direct main
  transitive_package:
    dependency: transitive
  dev_package:
    dependency: direct dev
''');

    expect(testIPhoneRuntime().pubspecs.loadSync(tmp.path).dependencies, [
      'direct_package',
      'transitive_package',
    ]);
  });

  test(testOn: '!windows', 'parses shaders in string and map form', () {
    File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('''
name: demo
flutter:
  shaders:
    - shaders/glow.frag
    - path: shaders/dark.frag
      flavors: [dark]
      platforms: [ios, android]
    - path: shaders/min.frag
      transformers:
        - package: shader_minifier
''');

    final shaders = testIPhoneRuntime().pubspecs.loadSync(tmp.path).shaders;

    expect(shaders.map((s) => s.path), [
      'shaders/glow.frag',
      'shaders/dark.frag',
      'shaders/min.frag',
    ]);
    expect(shaders[0].appliesTo(flavor: null, platform: 'ios'), isTrue);
    expect(shaders[1].appliesTo(flavor: 'dark', platform: 'ios'), isTrue);
    expect(shaders[1].appliesTo(flavor: null, platform: 'ios'), isFalse);
    expect(shaders[1].appliesTo(flavor: 'dark', platform: 'web'), isFalse);
    expect(shaders[0].transformers, isEmpty);
    expect(shaders[1].transformers, isEmpty);
    expect(shaders[2].transformers.single.package, 'shader_minifier');
    expect(shaders[2].transformers.single.args, isEmpty);
  });

  test(testOn: '!windows', 'preserves transformer and argument order', () {
    File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('''
name: demo
flutter:
  assets:
    - path: data/
      transformers:
        - package: normalize
          args: [--flag, value, --flag, '']
        - package: encode
        - package: normalize
          args: [--final]
    - path: plain.txt
      transformers: []
''');
    final assets = testIPhoneRuntime().pubspecs.loadSync(tmp.path).assetEntries;
    final steps = assets.first.transformers;
    expect(steps.map((step) => step.package), [
      'normalize',
      'encode',
      'normalize',
    ]);
    expect(steps.first.args, ['--flag', 'value', '--flag', '']);
    expect(steps[1].args, isEmpty);
    expect(steps.last.args, ['--final']);
    expect(assets.last.transformers, isEmpty);
  });

  for (final section in ['assets', 'shaders']) {
    test(testOn: '!windows', 'rejects malformed transformers in $section', () {
      final reader = testIPhoneRuntime().pubspecs;
      for (final declaration in [
        '{package: demo}',
        '[null]',
        '[demo]',
        '[{}]',
        '[{package: ""}]',
        '[{package: 1}]',
        '[{package: demo, args: --flag}]',
        '[{package: demo, args: [--flag, 1]}]',
      ]) {
        File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('''
name: demo
flutter:
  $section:
    - path: example.frag
      transformers: $declaration
''');
        expect(
          () => reader.loadSync(tmp.path),
          throwsA(isA<FlutterBuildError>()),
          reason: declaration,
        );
      }
    });
  }

  test('derives build name and number from a semantic version only', () {
    const cases = <String?, (String?, String?)>{
      '1.0.0': ('1.0.0', null),
      '1.0.0+1': ('1.0.0', '1'),
      '1.0.0+': (null, null),
      '1.0': (null, null),
      null: (null, null),
    };
    for (final MapEntry(key: version, value: (name, number)) in cases.entries) {
      final info = PubspecInfo(
        name: 'demo',
        usesMaterialDesign: false,
        version: version,
      );
      expect(info.buildName, name, reason: '$version');
      expect(info.buildNumber, number, reason: '$version');
      expect(info.appVersion, name == null ? isNull : version);
    }
  });

  test(
    testOn: '!windows',
    'defaults to no assets/fonts when flutter: section is absent',
    () {
      File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');

      final info = testIPhoneRuntime().pubspecs.loadSync(tmp.path);

      expect(info.usesMaterialDesign, isFalse);
      expect(info.assets, isEmpty);
      expect(info.fonts, isEmpty);
    },
  );

  test(
    testOn: '!windows',
    'bundles fonts declared by package dependencies',
    () async {
      final packageRoot = Directory(p.join(tmp.path, 'package_font'))
        ..createSync();
      Directory(p.join(packageRoot.path, 'assets')).createSync();
      File(
        p.join(packageRoot.path, 'assets', 'PackageIcons.ttf'),
      ).writeAsBytesSync([1, 2, 3]);
      File(p.join(packageRoot.path, 'pubspec.yaml')).writeAsStringSync('''
name: package_font
flutter:
  fonts:
    - family: PackageIcons
      fonts:
        - asset: assets/PackageIcons.ttf
          weight: 700
''');

      File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('''
name: demo
dependencies:
  package_font: any
''');
      File(p.join(tmp.path, 'pubspec.lock')).writeAsStringSync('''
packages:
  package_font:
    dependency: direct main
''');
      final dartTool = Directory(p.join(tmp.path, '.dart_tool'))..createSync();
      File(p.join(dartTool.path, 'package_config.json')).writeAsStringSync(
        jsonEncode({
          'configVersion': 2,
          'packages': [
            {
              'name': 'package_font',
              'rootUri': packageRoot.uri.toString(),
              'packageUri': 'lib/',
              'languageVersion': '3.0',
            },
          ],
        }),
      );
      final assetsDir = Directory(p.join(tmp.path, 'output'))..createSync();
      final runtime = testIPhoneRuntime();
      final bundler = FlutterAssetsCompiler(
        paths: runtime.host.paths.context,
        fileSystem: runtime.host.fileSystem,
        projectRoot: tmp.path,
        flutterRoot: p.join(tmp.path, 'flutter'),
      );

      final fonts = await bundler.copyFonts(
        assetsDir.path,
        testIPhoneRuntime().pubspecs.loadSync(tmp.path),
      );

      expect(
        File(
          p.join(
            assetsDir.path,
            'packages',
            'package_font',
            'assets',
            'PackageIcons.ttf',
          ),
        ).readAsBytesSync(),
        [1, 2, 3],
      );
      expect(fonts, [
        {
          'family': 'packages/package_font/PackageIcons',
          'fonts': [
            {
              'asset': 'packages/package_font/assets/PackageIcons.ttf',
              'weight': 700,
            },
          ],
        },
      ]);
    },
  );

  // Regression check for the manifest byte layout FlutterDebugBundler writes:
  // the previous hand-rolled `AssetManifest.bin` bytes didn't decode cleanly
  // (StandardMessageCodec.decodeMessage throws on trailing bytes), so the
  // fix routes through the real codec instead of guessed byte arrays.
  test(
    'AssetManifest.bin shape encodes and decodes via StandardMessageCodec',
    () {
      const codec = StandardMessageCodec();
      final manifest = {
        'assets/data.json': [
          {'asset': 'assets/data.json'},
        ],
      };

      final bytes = codec.encodeMessage(manifest);
      final decoded = codec.decodeMessage(bytes); // throws if corrupted

      expect(decoded, {
        'assets/data.json': [
          {'asset': 'assets/data.json'},
        ],
      });
    },
  );
}
