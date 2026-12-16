// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/composition/native_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/build/flutter_asset_transformer.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_assets_compiler.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/project/pubspec_info_reader.dart';

import 'flutter_test_log.dart';

void main() {
  /// `AssetManifest.bin` written by `flutter build bundle` (Flutter 3.47) for
  /// the project [writeProject] creates.
  final fixture = p.join(
    'test',
    'flutter',
    'fixtures',
    'asset_manifest_variants.bin',
  );

  late Directory tmp;
  late String app;
  late String out;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('xcross_assets_manifest_');
    app = p.join(tmp.path, 'app');
    out = p.join(tmp.path, 'out');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  void write(String path, String contents) => File(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(contents);

  void writeProject({
    String appAssets = '',
    String depAssets = '    - assets/',
  }) {
    final dep = p.join(tmp.path, 'dep');
    write(p.join(dep, 'assets', 'a.json'), 'd');
    write(p.join(dep, 'assets', '2.0x', 'a.json'), 'd2');
    write(p.join(dep, 'pubspec.yaml'), '''
name: dep
environment:
  sdk: ^3.0.0
flutter:
  assets:
$depAssets
''');
    write(p.join(app, 'assets', 'img', 'x.png'), 'i');
    write(p.join(app, 'assets', 'img', '3.0x', 'x.png'), 'i3');
    write(p.join(app, 'assets', 'img', 'sub', 'no.txt'), 'nested');
    write(p.join(app, 'assets', 'web.txt'), 'w');
    write(p.join(app, 'pubspec.yaml'), '''
name: app
environment:
  sdk: ^3.0.0
dependencies:
  dep:
    path: ../dep
flutter:
  assets:
    - assets/img/
    - path: assets/web.txt
      platforms: [web]
$appAssets''');
    write(
      p.join(app, '.dart_tool', 'package_config.json'),
      jsonEncode({
        'configVersion': 2,
        'packages': [
          {
            'name': 'dep',
            'rootUri': p.toUri('$dep${p.separator}').toString(),
            'packageUri': 'lib/',
          },
          {'name': 'app', 'rootUri': '../', 'packageUri': 'lib/'},
        ],
      }),
    );
    write(
      p.join(app, '.dart_tool', 'package_graph.json'),
      jsonEncode({
        'configVersion': 1,
        'roots': ['app'],
        'packages': [
          {
            'name': 'app',
            'dependencies': ['dep'],
            'devDependencies': <String>[],
          },
          {'name': 'dep', 'dependencies': <String>[]},
        ],
      }),
    );
  }

  Future<Map<String, List<String>>> bundle({
    Future<String> Function()? assembleAssets,
    String? assembledFonts,
  }) async {
    // The host's own file system and path style, so the test also runs on
    // Windows (the iPhone test runtime is a Linux host).
    final host = detectPlatformHost();
    final compiler = FlutterAssetsCompiler(
      fileSystem: host.fileSystem,
      paths: host.paths.context,
      projectRoot: app,
      assembledFonts: assembledFonts,
      flutterRoot: p.join(tmp.path, 'flutter'),
    );
    Directory(out).createSync();
    final pubspec = PubspecInfoReader(
      host.fileSystem,
      host.paths.context,
    ).loadSync(app);
    final manifest = await compiler.copyPubspecAssets(
      out,
      pubspec,
      transformer: FlutterAssetTransformer(
        runner: ProcessRunner(
          host,
          log: testFlutterLog(),
          configuration: ProcessConfiguration(
            normalizedTools: const {},
            effectiveChildEnvironment: {
              ...host.environment.values,
              'PUB_CACHE': p.join(tmp.path, 'pub-cache'),
            },
          ),
          stdinStream: const Stream<List<int>>.empty(),
          stdoutSink: stdout,
          stderrSink: stderr,
        ),
        dart: Platform.resolvedExecutable,
        buildMode: FlutterBuildMode.release,
        projectRoot: app,
        assembleAssets: assembleAssets,
      ),
    );
    compiler.writeManifests(
      out,
      manifest,
      await compiler.copyFonts(out, pubspec),
    );
    return manifest;
  }

  test(
    'bundles dependency assets, variants and filters like flutter_tools',
    () async {
      writeProject();
      final manifest = await bundle();

      expect(manifest, {
        'assets/img/x.png': ['assets/img/x.png', 'assets/img/3.0x/x.png'],
        'packages/dep/assets/a.json': [
          'packages/dep/assets/a.json',
          'packages/dep/assets/2.0x/a.json',
        ],
      });
      for (final key in [
        'assets/img/x.png',
        'assets/img/3.0x/x.png',
        'packages/dep/assets/a.json',
        'packages/dep/assets/2.0x/a.json',
      ]) {
        expect(
          File(p.joinAll([out, ...p.url.split(key)])).existsSync(),
          isTrue,
        );
      }
      // Directory entries are non-recursive; web-only entries are skipped.
      expect(
        File(p.join(out, 'assets', 'img', 'sub', 'no.txt')).existsSync(),
        isFalse,
      );
      expect(File(p.join(out, 'assets', 'web.txt')).existsSync(), isFalse);
      expect(File(p.join(out, 'AssetManifest.json')).existsSync(), isFalse);

      expect(
        File(p.join(out, 'AssetManifest.bin')).readAsBytesSync(),
        File(fixture).readAsBytesSync(),
      );
      expect(File(p.join(out, 'FontManifest.json')).readAsStringSync(), '[]');
    },
  );

  test(
    'keeps logical keys but encodes physical files and variants once',
    () async {
      writeProject();
      const name = '日本 #1%20.png';
      const encoded = '%E6%97%A5%E6%9C%AC%20%231%2520.png';
      write(p.join(app, 'assets', 'img', name), 'app');
      write(p.join(tmp.path, 'dep', 'assets', name), 'dep');
      write(p.join(tmp.path, 'dep', 'assets', '2.0x', name), 'variant');
      final manifest = await bundle();
      expect(manifest['assets/img/$name'], ['assets/img/$name']);
      expect(manifest['packages/dep/assets/$name'], [
        'packages/dep/assets/$name',
        'packages/dep/assets/2.0x/$name',
      ]);
      expect(
        File(p.join(out, 'assets', 'img', encoded)).readAsStringSync(),
        'app',
      );
      final dep = p.join(out, 'packages', 'dep', 'assets');
      expect(File(p.join(dep, encoded)).readAsStringSync(), 'dep');
      expect(File(p.join(dep, '2.0x', encoded)).readAsStringSync(), 'variant');
      expect(File(p.join(dep, name)).existsSync(), isFalse);
    },
  );

  test(
    'font manifest resolves the encoded SDK subset, not the original',
    () async {
      writeProject(
        appAssets: '''
  fonts:
    - family: Test
      fonts:
        - asset: 'assets/My%20#字.ttf'
''',
      );
      final staged = p.join(tmp.path, 'sdk');
      const encoded = 'My%20%23%E5%AD%97.ttf';
      write(p.join(app, 'assets', 'My #字.ttf'), 'original');
      write(p.join(staged, 'assets', encoded), 'subset');
      final manifest = await bundle(assembledFonts: staged);
      expect(manifest['assets/My #字.ttf'], ['assets/My #字.ttf']);
      expect(
        File(p.join(out, 'FontManifest.json')).readAsStringSync(),
        '[{"family":"Test","fonts":[{"asset":"assets/$encoded"}]}]',
      );
      expect(File(p.join(out, 'assets', encoded)).readAsStringSync(), 'subset');
    },
  );

  test(
    'decodes package font URIs once and preserves literal percent',
    () async {
      writeProject(
        appAssets: '''
  fonts:
    - family: Test
      fonts:
        - asset: packages/dep/My%20Font.ttf
        - asset: assets/100%.ttf
        - asset: assets/My%2520Font.ttf
''',
      );
      write(p.join(tmp.path, 'dep', 'lib', 'My Font.ttf'), 'package');
      write(p.join(app, 'assets', '100%.ttf'), 'percent');
      write(p.join(app, 'assets', 'My%20Font.ttf'), 'literal');
      final manifest = await bundle();
      expect(
        manifest.keys,
        containsAll([
          'packages/dep/My Font.ttf',
          'assets/100%.ttf',
          'assets/My%20Font.ttf',
        ]),
      );
      expect(
        File(p.join(out, 'packages/dep/My%20Font.ttf')).readAsStringSync(),
        'package',
      );
      expect(
        File(p.join(out, 'assets/100%25.ttf')).readAsStringSync(),
        'percent',
      );
      expect(
        File(p.join(out, 'assets/My%2520Font.ttf')).readAsStringSync(),
        'literal',
      );
    },
  );

  test('preserves reserved escapes from the SDK font URI', () async {
    writeProject(
      appAssets: '''
  fonts:
    - family: Test
      fonts:
        - asset: assets/A%40B.ttf
''',
    );
    final staged = p.join(tmp.path, 'sdk');
    write(p.join(app, 'assets', 'A@B.ttf'), 'original');
    write(p.join(staged, 'assets', 'A%40B.ttf'), 'subset');
    final manifest = await bundle(assembledFonts: staged);
    expect(manifest['assets/A@B.ttf'], ['assets/A@B.ttf']);
    expect(
      File(p.join(out, 'assets', 'A%40B.ttf')).readAsStringSync(),
      'subset',
    );
    expect(File(p.join(out, 'assets', 'A@B.ttf')).existsSync(), isFalse);
    expect(
      File(p.join(out, 'FontManifest.json')).readAsStringSync(),
      contains('assets/A%40B.ttf'),
    );
  });

  test('allows colons in nested POSIX font filenames', () async {
    writeProject(
      appAssets: '''
  fonts:
    - family: Test
      fonts:
        - asset: assets/A:B.ttf
''',
    );
    write(p.join(app, 'assets', 'A:B.ttf'), 'original');
    final manifest = await bundle();
    expect(manifest['assets/A:B.ttf'], ['assets/A:B.ttf']);
    expect(
      File(p.join(out, 'assets', 'A:B.ttf')).readAsStringSync(),
      'original',
    );
  }, testOn: '!windows');

  for (final path in [
    '%2e%2e/outside.ttf',
    'assets/..%2F..%2Foutside.ttf',
    '%5Coutside.ttf',
    '/outside.ttf',
    'assets/%FF.ttf',
  ]) {
    test('rejects unsafe font path $path', () async {
      writeProject(
        appAssets:
            '''
  fonts:
    - family: Test
      fonts:
        - asset: '$path'
''',
      );
      final outside = p.join(tmp.path, 'outside.ttf');
      write(outside, 'unchanged');
      await expectLater(
        bundle(),
        throwsA(
          isA<FlutterBuildError>().having(
            (e) => e.toString(),
            'message',
            contains('Invalid font asset path'),
          ),
        ),
      );
      expect(File(outside).readAsStringSync(), 'unchanged');
    });
  }

  test('writes package font descriptors in flutter_tools order', () async {
    writeProject(
      depAssets: '''
    - assets/
  fonts:
    - family: Test
      fonts:
        - asset: My%20font.ttf
          style: italic
          weight: 600''',
    );
    write(p.join(tmp.path, 'dep', 'My font.ttf'), 'font');
    await bundle();
    expect(
      File(p.join(out, 'FontManifest.json')).readAsStringSync(),
      '[{"family":"packages/dep/Test","fonts":[{"weight":600,'
      '"style":"italic","asset":"packages/dep/My%20font.ttf"}]}]',
    );
  });

  test('parses the device pixel ratio of variant directories', () {
    expect(FlutterAssetsCompiler.devicePixelRatio('a/2.0x/b.png'), 2.0);
    expect(FlutterAssetsCompiler.devicePixelRatio('a/3x/b.png'), 3.0);
    expect(FlutterAssetsCompiler.devicePixelRatio('a/b.png'), isNull);
    expect(FlutterAssetsCompiler.devicePixelRatio('b.png'), isNull);
  });

  test(
    'reuses one Flutter assembly for transformed dependency variants',
    () async {
      writeProject(
        depAssets: '''
    - path: assets/
      transformers:
        - package: must_not_run''',
      );
      final assembled = p.join(tmp.path, 'assembled');
      final assets = p.join(assembled, 'packages', 'dep', 'assets');
      write(p.join(assets, 'a.json'), 'transformed');
      write(p.join(assets, '2.0x', 'a.json'), 'scaled');
      File(fixture).copySync(p.join(assembled, 'AssetManifest.bin'));
      var calls = 0;
      await bundle(
        assembleAssets: () async {
          calls++;
          return assembled;
        },
      );
      expect(calls, 1);
      final output = p.join(out, 'packages', 'dep', 'assets');
      expect(File(p.join(output, 'a.json')).readAsStringSync(), 'transformed');
      expect(
        File(p.join(output, '2.0x', 'a.json')).readAsStringSync(),
        'scaled',
      );
    },
  );

  test(
    'chains transformers and transforms dependency directory variants',
    () async {
      final dep = p.join(tmp.path, 'dep');
      write(p.join(dep, 'bin', 'dep.dart'), r'''
import 'dart:io';

void main(List<String> args) {
  if (!args[0].startsWith('--input=') || !args[1].startsWith('--output=')) {
    throw ArgumentError('Expected input and output flags');
  }
  final input = File(args[0].substring('--input='.length));
  final output = File(args[1].substring('--output='.length));
  final extension = args.last == 'variant' ? '.json' : '.txt';
  if (!input.path.endsWith(extension) || !output.path.endsWith(extension)) {
    throw ArgumentError('Missing file extension');
  }
  if (!File('assets/selected.txt').existsSync()) throw StateError('Not in app');
  final mode = Platform.environment['FLUTTER_BUILD_MODE'];
  output.writeAsStringSync('${input.readAsStringSync()}|${args.skip(2).join(':')}@$mode');
}
''');
      write(p.join(app, 'assets', 'filtered.txt'), 'filtered');
      write(p.join(app, 'assets', 'selected.txt'), 'original');
      write(p.join(dep, 'lib', 'art', 'label.txt'), 'label');
      write(p.join(dep, 'lib', 'art', '2.0x', 'label.txt'), 'larger');
      writeProject(
        appAssets: '''
    - path: assets/selected.txt
      transformers:
        - package: dep
          args: ['first stage', 'one']
        - package: dep
          args: ['second']
    - path: assets/filtered.txt
      platforms: [web]
      transformers:
        - package: must_not_run
    - path: packages/dep/art/
      transformers:
        - package: dep
          args: [directory]
    - path: packages/dep/art/2.0x/label.txt
      transformers:
        - package: dep
          args: [explicit]
''',
        depAssets: '''
    - path: assets/
      platforms: [ios]
      transformers:
        - package: dep
          args: ['variant']''',
      );
      // Stale output absent from the manifest, and an Android assembly's
      // matching key for an iOS-specific declaration, must both be ignored.
      final assembled = p.join(tmp.path, 'assembled');
      write(p.join(assembled, 'assets', 'selected.txt'), 'stale');
      write(
        p.join(assembled, 'packages', 'dep', 'assets', 'a.json'),
        'android',
      );
      File(fixture).copySync(p.join(assembled, 'AssetManifest.bin'));
      final manifest = await bundle(assembleAssets: () async => assembled);
      expect(manifest, {
        'packages/dep/art/label.txt': [
          'packages/dep/art/label.txt',
          'packages/dep/art/2.0x/label.txt',
        ],
        'packages/dep/art/2.0x/label.txt': ['packages/dep/art/2.0x/label.txt'],
        'assets/selected.txt': ['assets/selected.txt'],
        'assets/img/x.png': ['assets/img/x.png', 'assets/img/3.0x/x.png'],
        'packages/dep/assets/a.json': [
          'packages/dep/assets/a.json',
          'packages/dep/assets/2.0x/a.json',
        ],
      });
      String read(String root, String key) =>
          File(p.joinAll([root, ...p.url.split(key)])).readAsStringSync();
      expect(
        read(out, 'assets/selected.txt'),
        'original|first stage:one@release|second@release',
      );
      expect(read(out, 'assets/img/x.png'), 'i');
      expect(
        read(out, 'packages/dep/art/label.txt'),
        'label|directory@release',
      );
      expect(
        read(out, 'packages/dep/art/2.0x/label.txt'),
        'larger|explicit@release',
      );
      expect(read(out, 'packages/dep/assets/a.json'), 'd|variant@release');
      expect(
        read(out, 'packages/dep/assets/2.0x/a.json'),
        'd2|variant@release',
      );
      expect(read(app, 'assets/selected.txt'), 'original');
      expect(read(dep, 'assets/a.json'), 'd');
      expect(read(dep, 'assets/2.0x/a.json'), 'd2');
      expect(File(p.join(out, 'assets', 'filtered.txt')).existsSync(), isFalse);
    },
  );
}
