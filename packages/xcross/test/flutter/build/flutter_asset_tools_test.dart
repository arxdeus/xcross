// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:path/path.dart' as p;
import 'package:record_use/record_use.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/errors/build_error.dart';
import 'package:xcross/src/shared/flutter/build/flutter_asset_transformer.dart';
import 'package:xcross/src/shared/flutter/build/icon_tree_shaker.dart';
import 'package:xcross/src/shared/flutter/build/impeller_shader_compiler.dart';
import 'package:xcross/src/shared/flutter/flutter_assets_compiler.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';

import '../flutter_test_log.dart';
import '../flutter_test_runtime.dart';

void main() {
  late Directory tmp;
  late LinuxHost host;
  late ProcessRunner<LinuxHost> runner;
  late RecordingFlutterLogOutput output;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('xcross_asset_tools_');
    host = LinuxHost(currentDirectory: tmp.path, temporaryDirectory: tmp.path);
    output = RecordingFlutterLogOutput();
    runner = ProcessRunner(
      host,
      log: Log(output: output),
      stdinStream: const Stream<List<int>>.empty(),
      stdoutSink: IOSink(StreamController<List<int>>().sink),
      stderrSink: IOSink(StreamController<List<int>>().sink),
    );
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  String script(String name, String body) {
    final file = File(p.join(tmp.path, 'tools', name))
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n$body');
    host.fileSystem.makeExecutable(file.path);
    return file.path;
  }

  /// Stand-in impellerc: records its arguments and writes the `--sl` and
  /// `--spirv` outputs like the real compiler.
  String impellerc() => script('impellerc', r'''
for argument in "$@"; do
  case "$argument" in
    --sl=*) sl="${argument#--sl=}" ;;
    --spirv=*) spirv="${argument#--spirv=}" ;;
    --input=*) input="${argument#--input=}" ;;
  esac
done
printf '%s\n' "$*" >> "$(dirname "$0")/impellerc.log"
printf 'IPLR:%s' "$(cat "$input")" > "$sl"
printf 'spirv' > "$spirv"
''');

  group('ImpellerShaderCompiler', () {
    test('passes the iOS runtime stage arguments flutter_tools uses', () {
      final compiler = ImpellerShaderCompiler(
        runner: runner,
        impellerc: '/engine/impellerc',
        shaderLib: '/engine/shader_lib',
      );
      expect(
        compiler.arguments(
          source: '/app/shaders/glow.frag',
          output: '/out/flutter_assets/shaders/glow.frag',
        ),
        [
          '--runtime-stage-metal',
          '--iplr',
          '--sl=/out/flutter_assets/shaders/glow.frag',
          '--spirv=/out/flutter_assets/shaders/glow.frag.spirv',
          '--input=/app/shaders/glow.frag',
          '--input-type=frag',
          '--include=/app/shaders',
          '--include=/engine/shader_lib',
        ],
      );
    });

    test('writes the runtime stage and drops the SPIR-V side output', () async {
      final source = File(p.join(tmp.path, 'glow.frag'))
        ..writeAsStringSync('void main() {}');
      final output = p.join(tmp.path, 'assets', 'shaders', 'glow.frag');
      await ImpellerShaderCompiler(
        runner: runner,
        impellerc: impellerc(),
        shaderLib: '/engine/shader_lib',
      ).compile(source: source.path, output: output);
      expect(File(output).readAsStringSync(), 'IPLR:void main() {}');
      expect(File('$output.spirv').existsSync(), isFalse);
    });

    test('fails the build when impellerc fails', () async {
      final source = File(p.join(tmp.path, 'broken.frag'))
        ..writeAsStringSync('nope');
      await expectLater(
        ImpellerShaderCompiler(
          runner: runner,
          impellerc: script('impellerc', 'echo "syntax error" >&2\nexit 1\n'),
          shaderLib: '/engine/shader_lib',
        ).compile(
          source: source.path,
          output: p.join(tmp.path, 'out', 'broken.frag'),
        ),
        throwsA(anything),
      );
    });
  });

  group('FlutterAssetsCompiler shaders', () {
    late String flutterRoot;
    late String assets;

    setUp(() {
      flutterRoot = p.join(tmp.path, 'flutter');
      assets = p.join(tmp.path, 'flutter_assets');
      Directory(p.join(tmp.path, '.dart_tool')).createSync();
      File(
        p.join(tmp.path, '.dart_tool', 'package_config.json'),
      ).writeAsStringSync('{"configVersion":2,"packages":[]}');
    });

    void frameworkShader(String layer, String name) {
      File(
          p.join(
            flutterRoot,
            'packages',
            'flutter',
            'lib',
            'src',
            layer,
            'shaders',
            name,
          ),
        )
        ..createSync(recursive: true)
        ..writeAsStringSync('$layer/$name');
    }

    FlutterAssetsCompiler compiler({String? flavor}) => FlutterAssetsCompiler(
      fileSystem: host.fileSystem,
      paths: host.paths.context,
      projectRoot: tmp.path,
      flutterRoot: flutterRoot,
      flavor: flavor,
    );

    Future<void> compileShaders(
      Map<String, List<String>> manifest, {
      String? flavor,
      String dart = '/unused/dart',
    }) => compiler(flavor: flavor).compileShaders(
      assets,
      testIPhoneRuntime().pubspecs.loadSync(tmp.path),
      ImpellerShaderCompiler(
        runner: runner,
        impellerc: impellerc(),
        shaderLib: '/engine/shader_lib',
      ),
      manifest,
      transformer: FlutterAssetTransformer(
        runner: runner,
        dart: dart,
        buildMode: FlutterBuildMode.profile,
        projectRoot: tmp.path,
      ),
    );

    test('bundles the framework shaders, preferring the widgets layer', () {
      frameworkShader('material', 'ink_sparkle.frag');
      frameworkShader('material', 'stretch_effect.frag');
      frameworkShader('widgets', 'stretch_effect.frag');
      expect(compiler().frameworkShaders(), {
        'shaders/ink_sparkle.frag': p.join(
          flutterRoot,
          'packages',
          'flutter',
          'lib',
          'src',
          'material',
          'shaders',
          'ink_sparkle.frag',
        ),
        'shaders/stretch_effect.frag': p.join(
          flutterRoot,
          'packages',
          'flutter',
          'lib',
          'src',
          'widgets',
          'shaders',
          'stretch_effect.frag',
        ),
      });
    });

    test('falls back to the material stretch shader on older SDKs', () {
      frameworkShader('material', 'stretch_effect.frag');
      expect(compiler().frameworkShaders(), {
        'shaders/stretch_effect.frag': p.join(
          flutterRoot,
          'packages',
          'flutter',
          'lib',
          'src',
          'material',
          'shaders',
          'stretch_effect.frag',
        ),
      });
    });

    test(
      'compiles app, package and framework shaders and lists declared ones',
      () async {
        frameworkShader('material', 'ink_sparkle.frag');
        frameworkShader('widgets', 'stretch_effect.frag');
        final package = Directory(p.join(tmp.path, 'effects'))..createSync();
        File(p.join(package.path, 'shaders', 'blur.frag'))
          ..createSync(recursive: true)
          ..writeAsStringSync('blur');
        File(p.join(package.path, 'pubspec.yaml')).writeAsStringSync('''
name: effects
flutter:
  shaders:
    - shaders/blur.frag
''');
        File(
          p.join(tmp.path, '.dart_tool', 'package_config.json'),
        ).writeAsStringSync(
          jsonEncode({
            'configVersion': 2,
            'packages': [
              {
                'name': 'effects',
                'rootUri': package.uri.toString(),
                'packageUri': 'lib/',
              },
            ],
          }),
        );
        File(p.join(tmp.path, 'shaders', 'glow.frag'))
          ..createSync(recursive: true)
          ..writeAsStringSync('glow');
        File(
          p.join(tmp.path, 'shaders', 'dark.frag'),
        ).writeAsStringSync('dark');
        File(p.join(tmp.path, 'shaders', 'web.frag')).writeAsStringSync('web');
        File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('''
name: demo
dependencies:
  effects: any
flutter:
  shaders:
    - shaders/glow.frag
    - path: shaders/dark.frag
      flavors: [dark]
    - path: shaders/web.frag
      platforms: [web]
''');
        final manifest = <String, List<String>>{};
        await compileShaders(manifest, flavor: 'dark');
        String read(String key) =>
            File(p.joinAll([assets, ...p.url.split(key)])).readAsStringSync();
        expect(read('shaders/glow.frag'), 'IPLR:glow');
        expect(read('shaders/dark.frag'), 'IPLR:dark');
        expect(read('packages/effects/shaders/blur.frag'), 'IPLR:blur');
        expect(
          read('shaders/ink_sparkle.frag'),
          'IPLR:material/ink_sparkle.frag',
        );
        expect(
          read('shaders/stretch_effect.frag'),
          'IPLR:widgets/stretch_effect.frag',
        );
        expect(
          File(p.join(assets, 'shaders', 'web.frag')).existsSync(),
          isFalse,
        );
        expect(manifest, {
          'shaders/glow.frag': ['shaders/glow.frag'],
          'shaders/dark.frag': ['shaders/dark.frag'],
          'packages/effects/shaders/blur.frag': [
            'packages/effects/shaders/blur.frag',
          ],
        });
      },
    );

    test(
      'resolves packages/<pkg>/ shader paths inside the package lib (#110)',
      () async {
        // material_ui declares `packages/material_ui/shaders/ink_sparkle.frag`,
        // which flutter_tools resolves to `<material_ui>/lib/shaders/...`.
        final package = Directory(p.join(tmp.path, 'material_ui'))
          ..createSync();
        File(p.join(package.path, 'lib', 'shaders', 'ink_sparkle.frag'))
          ..createSync(recursive: true)
          ..writeAsStringSync('sparkle');
        File(p.join(package.path, 'pubspec.yaml')).writeAsStringSync('''
name: material_ui
flutter:
  shaders:
    - packages/material_ui/shaders/ink_sparkle.frag
''');
        File(p.join(tmp.path, '.dart_tool', 'package_config.json'))
          ..createSync(recursive: true)
          ..writeAsStringSync(
            jsonEncode({
              'configVersion': 2,
              'packages': [
                {
                  'name': 'material_ui',
                  'rootUri': package.uri.toString(),
                  'packageUri': 'lib/',
                },
              ],
            }),
          );
        File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('''
name: demo
dependencies:
  material_ui: any
''');
        final manifest = <String, List<String>>{};
        await compileShaders(manifest);
        const key = 'packages/material_ui/shaders/ink_sparkle.frag';
        expect(
          File(p.joinAll([assets, ...p.url.split(key)])).readAsStringSync(),
          'IPLR:sparkle',
        );
        expect(manifest, {
          key: [key],
        });
      },
    );

    test('skips flavored shaders when building without that flavor', () async {
      File(p.join(tmp.path, 'shaders', 'dark.frag'))
        ..createSync(recursive: true)
        ..writeAsStringSync('dark');
      File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('''
name: demo
flutter:
  shaders:
    - path: shaders/dark.frag
      flavors: [dark]
''');
      final manifest = <String, List<String>>{};
      await compileShaders(manifest);
      expect(manifest, isEmpty);
      expect(Directory(assets).existsSync(), isFalse);
    });

    for (final conflict in const {
      'shaders/glow.frag': 'is also defined as an asset',
      'shaders/': 'is included in the asset directory',
    }.entries) {
      final assetsEntry = conflict.key;
      final reason = conflict.value;
      test('rejects a shader declared as an asset ($assetsEntry)', () async {
        File(p.join(tmp.path, 'shaders', 'glow.frag'))
          ..createSync(recursive: true)
          ..writeAsStringSync('glow');
        File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('''
name: demo
flutter:
  assets:
    - $assetsEntry
  shaders:
    - shaders/glow.frag
''');
        await expectLater(
          compileShaders({}),
          throwsA(
            isA<XcrossBuildError>().having(
              (e) => e.toString(),
              'message',
              contains(reason),
            ),
          ),
        );
      });
    }

    test('reports a missing declared shader', () async {
      File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('''
name: demo
flutter:
  shaders:
    - shaders/missing.frag
''');
      await expectLater(compileShaders({}), throwsA(isA<XcrossBuildError>()));
    });

    group('shader transformers', () {
      const key = 'shaders/glow.frag';
      late File source;
      setUp(() {
        source = File(p.join(tmp.path, 'shaders', 'glow.frag'))
          ..createSync(recursive: true)
          ..writeAsStringSync('glow');
        File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync('''
name: demo
flutter:
  shaders:
    - path: $key
      transformers:
        - package: shader_minifier
''');
      });

      tearDown(() {
        expect(source.readAsStringSync(), 'glow');
        expect(
          tmp.listSync().where(
            (e) => p.basename(e.path).startsWith('xcross-asset-'),
          ),
          isEmpty,
        );
      });

      test('transforms before compilation and keeps local includes', () async {
        final dart = script('dart', r'''
set -eu
[ "$1" = run ] && [ "$2" = shader_minifier ] || exit 1
input="${3#--input=}"
output="${4#--output=}"
printf '%s:%s' "$FLUTTER_BUILD_MODE" "$(cat "$input")" > "$output"
printf 'mutated' > "$input"
''');
        final manifest = <String, List<String>>{};
        await compileShaders(manifest, dart: dart);
        expect(manifest, {
          key: [key],
        });
        expect(
          File(p.join(assets, 'shaders', 'glow.frag')).readAsStringSync(),
          'IPLR:profile:glow',
        );
        expect(
          File(p.join(tmp.path, 'tools', 'impellerc.log')).readAsStringSync(),
          contains('--include=${source.parent.path} '),
        );
      });

      for (final failure in const {
        7: 'exited with code 7',
        0: 'did not produce an output file',
      }.entries) {
        final code = failure.key;
        final reason = failure.value;
        test(
          'reports when a transformer $reason and skips compilation',
          () async {
            final dart = script('dart', 'echo diagnostic >&2\nexit $code\n');
            await expectLater(
              compileShaders({}, dart: dart),
              throwsA(
                isA<XcrossBuildError>().having(
                  (e) => e.message,
                  'message',
                  allOf(
                    contains('shader_minifier'),
                    contains(key),
                    contains(reason),
                    contains('diagnostic'),
                  ),
                ),
              ),
            );
            expect(Directory(assets).existsSync(), isFalse);
          },
        );
      }
    });
  });

  group('IconTreeShaker', () {
    String constFinderOutput(Object json) =>
        script('dart', "cat <<'JSON'\n${jsonEncode(json)}\nJSON\n");

    /// Stand-in font-subset: records argv and the code points from stdin, and
    /// writes a small subset like the real tool.
    String fontSubset() => script('font-subset', r'''
read -r codepoints
printf '%s|%s\n' "$*" "$codepoints" >> "$(dirname "$0")/font-subset.log"
printf 'subset' > "$1"
''');

    IconTreeShaker<LinuxHost> shaker({
      required String dart,
      String? recordedUsesPath,
    }) => IconTreeShaker(
      runner: runner,
      dart: dart,
      constFinder: '/engine/const_finder.dart.snapshot',
      fontSubset: fontSubset(),
      recordedUsesPath: recordedUsesPath,
    );

    const iconDataClass = Class(
      'IconData',
      Library('package:flutter/src/widgets/icon_data.dart'),
    );

    const loadingUnit = LoadingUnit('root');

    String writeRecordings(
      Map<DefinitionWithInstances, List<InstanceReference>> instances,
    ) {
      final file = File(p.join(tmp.path, 'recorded_uses.json'))
        ..writeAsStringSync(
          jsonEncode(Recordings(calls: {}, instances: instances).toJson()),
        );
      return file.path;
    }

    InstanceConstantReference recordedIcon(
      int codePoint, {
      String? family,
      String? package,
    }) => InstanceConstantReference(
      instanceConstant: InstanceConstant(
        definition: iconDataClass,
        fields: {
          'codePoint': IntConstant(codePoint),
          'fontFamily': family == null
              ? const NullConstant()
              : StringConstant(family),
          if (package != null) 'fontPackage': StringConstant(package),
        },
      ),
      loadingUnit: loadingUnit,
    );

    test('maps constant IconData to font family keys', () async {
      final constants = await shaker(
        dart: constFinderOutput({
          'constantInstances': [
            {'codePoint': 58019, 'fontFamily': 'MaterialIcons'},
            {'codePoint': 57490.0, 'fontFamily': 'MaterialIcons'},
            {
              'codePoint': 61440,
              'fontFamily': 'CupertinoIcons',
              'fontPackage': 'cupertino_icons',
            },
            {'codePoint': 1, 'fontFamily': null},
          ],
          'nonConstantLocations': <Object>[],
        }),
      ).findConstants('/app.dill');
      expect(constants, {
        'MaterialIcons': [58019, 57490],
        'packages/cupertino_icons/CupertinoIcons': [61440],
      });
    });

    test('fails on non-constant IconData like flutter build does', () async {
      await expectLater(
        shaker(
          dart: constFinderOutput({
            'constantInstances': <Object>[],
            'nonConstantLocations': [
              {'file': 'lib/main.dart', 'line': 3, 'column': 9},
            ],
          }),
        ).findConstants('/app.dill'),
        throwsA(
          isA<XcrossBuildError>().having(
            (e) => e.toString(),
            'message',
            allOf(
              contains('lib/main.dart:3:9'),
              contains('--no-tree-shake-icons'),
            ),
          ),
        ),
      );
    });

    test('reports a failing const_finder', () async {
      await expectLater(
        shaker(
          dart: script('dart', 'echo boom >&2\nexit 3\n'),
        ).findConstants('/app.dill'),
        throwsA(
          isA<XcrossBuildError>().having(
            (e) => e.toString(),
            'message',
            contains('boom'),
          ),
        ),
      );
    });

    test(
      'maps recorded IconData instances and constructor arguments',
      () async {
        const unrelatedClass = Class(
          'IconData',
          Library('package:unrelated/icons.dart'),
        );

        final recording = writeRecordings({
          iconDataClass: [
            recordedIcon(58019, family: 'MaterialIcons'),
            recordedIcon(
              61440,
              family: 'CupertinoIcons',
              package: 'cupertino_icons',
            ),
            recordedIcon(1),
            const InstanceCreationReference(
              definition: iconDataClass,
              loadingUnit: loadingUnit,
              positionalArguments: [IntConstant(57490)],
              namedArguments: {'fontFamily': StringConstant('MaterialIcons')},
            ),
          ],
          unrelatedClass: [
            const InstanceCreationReference(
              definition: unrelatedClass,
              loadingUnit: loadingUnit,
              positionalArguments: [NonConstant()],
              namedArguments: {},
            ),
          ],
        });

        final constants = await shaker(
          dart: '/unused',
          recordedUsesPath: recording,
        ).findConstants('/app.dill');

        expect(constants, {
          'MaterialIcons': [58019, 57490],
          'packages/cupertino_icons/CupertinoIcons': [61440],
        });
      },
    );

    test('rejects non-constant recorded IconData usages', () async {
      const references = <InstanceReference>[
        InstanceCreationReference(
          definition: iconDataClass,
          loadingUnit: loadingUnit,
          positionalArguments: [NonConstant()],
          namedArguments: {},
        ),
        InstanceCreationReference(
          definition: iconDataClass,
          loadingUnit: loadingUnit,
          positionalArguments: [IntConstant(58019)],
          namedArguments: {'fontFamily': NonConstant()},
        ),
        ConstructorTearoffReference(
          definition: iconDataClass,
          loadingUnit: loadingUnit,
        ),
      ];

      for (final reference in references) {
        final recording = writeRecordings({
          iconDataClass: [reference],
        });

        await expectLater(
          shaker(
            dart: '/unused',
            recordedUsesPath: recording,
          ).findConstants('/app.dill'),
          throwsA(
            isA<XcrossBuildError>().having(
              (e) => e.toString(),
              'message',
              allOf(
                contains('non-constant'),
                contains('--no-tree-shake-icons'),
              ),
            ),
          ),
        );
      }
    });

    test('rejects missing and empty recorded usage files', () async {
      final file = File(p.join(tmp.path, 'recorded_uses.json'));

      for (final createEmptyFile in [false, true]) {
        if (createEmptyFile) file.createSync();

        await expectLater(
          shaker(
            dart: '/unused',
            recordedUsesPath: file.path,
          ).findConstants('/app.dill'),
          throwsA(
            isA<XcrossBuildError>().having(
              (e) => e.toString(),
              'message',
              contains('Missing or empty recorded icon usage'),
            ),
          ),
        );
      }
    });

    test('rejects malformed recorded usage data', () async {
      final file = File(p.join(tmp.path, 'recorded_uses.json'));

      for (final content in ['{invalid', '[]']) {
        file.writeAsStringSync(content);

        await expectLater(
          shaker(
            dart: '/unused',
            recordedUsesPath: file.path,
          ).findConstants('/app.dill'),
          throwsA(
            isA<XcrossBuildError>().having(
              (e) => e.toString(),
              'message',
              contains('Invalid recorded icon usage'),
            ),
          ),
        );
      }
    });

    test(
      'subsets recorded icon fonts and retains unused framework fallbacks',
      () async {
        final assets = Directory(p.join(tmp.path, 'assets'))..createSync();

        final material = File(p.join(assets.path, 'MaterialIcons.otf'))
          ..writeAsBytesSync(List<int>.filled(4096, 7));

        final cupertino = File(p.join(assets.path, 'CupertinoIcons.ttf'))
          ..writeAsBytesSync(List<int>.filled(4096, 7));

        final body = File(p.join(assets.path, 'Body.ttf'))
          ..writeAsBytesSync(List<int>.filled(64, 1));

        final recording = writeRecordings({
          iconDataClass: [recordedIcon(58019, family: 'MaterialIcons')],
        });

        await shaker(dart: '/unused', recordedUsesPath: recording).shake(
          assetsDir: assets.path,
          appDill: '/app.dill',
          fontManifest: [
            {
              'family': 'MaterialIcons',
              'fonts': [
                {'asset': 'MaterialIcons.otf'},
              ],
            },
            {
              'family': 'packages/cupertino_icons/CupertinoIcons',
              'fonts': [
                {'asset': 'CupertinoIcons.ttf'},
              ],
            },
            {
              'family': 'Body',
              'fonts': [
                {'asset': 'Body.ttf'},
              ],
            },
          ],
        );

        expect(material.readAsStringSync(), 'subset');
        expect(cupertino.readAsStringSync(), 'subset');
        expect(body.lengthSync(), 64);

        expect(
          File(p.join(tmp.path, 'tools', 'font-subset.log')).readAsLinesSync(),
          [
            '${material.path}.subset ${material.path}|58019',
            '${cupertino.path}.subset ${cupertino.path}|62418',
          ],
        );
      },
    );

    test('selects only single-file families the app references', () {
      expect(
        IconTreeShaker.iconFonts(
          [
            {
              'family': 'MaterialIcons',
              'fonts': [
                {'asset': 'fonts/MaterialIcons-Regular.otf'},
              ],
            },
            {
              'family': 'Body',
              'fonts': [
                {'asset': 'fonts/Body-Regular.ttf'},
                {'asset': 'fonts/Body-Bold.ttf', 'weight': 700},
              ],
            },
          ],
          {'MaterialIcons'},
        ),
        {'MaterialIcons': 'fonts/MaterialIcons-Regular.otf'},
      );
      expect(
        () => IconTreeShaker.iconFonts(
          [
            {
              'family': 'Icons',
              'fonts': [
                {'asset': 'a.ttf'},
                {'asset': 'b.ttf'},
              ],
            },
          ],
          {'Icons'},
        ),
        throwsA(isA<XcrossBuildError>()),
      );
    });

    test('accepts TrueType and OpenType files only', () {
      final header = List<int>.filled(12, 0);
      final woff2 = [...ascii.encode('wOF2'), ...List<int>.filled(8, 0)];
      expect(IconTreeShaker.isTrueTypeFont('Icons.ttf', header), isTrue);
      expect(IconTreeShaker.isTrueTypeFont('Icons.OTF', header), isTrue);
      expect(IconTreeShaker.isTrueTypeFont('Icons.woff', header), isFalse);
      expect(IconTreeShaker.isTrueTypeFont('Icons.ttf', woff2), isFalse);
      expect(IconTreeShaker.isTrueTypeFont('Icons.ttf', [0, 1]), isFalse);
    });

    test(
      'subsets referenced fonts in place through stdin code points',
      () async {
        final assets = Directory(p.join(tmp.path, 'assets'))..createSync();
        final material =
            File(p.join(assets.path, 'fonts', 'MaterialIcons-Regular.otf'))
              ..createSync(recursive: true)
              ..writeAsBytesSync(List<int>.filled(4096, 7));
        final unused = File(p.join(assets.path, 'fonts', 'Other.ttf'))
          ..writeAsBytesSync(List<int>.filled(64, 1));
        await shaker(
          dart: constFinderOutput({
            'constantInstances': [
              {'codePoint': 58019, 'fontFamily': 'MaterialIcons'},
              {'codePoint': 57490, 'fontFamily': 'MaterialIcons'},
            ],
            'nonConstantLocations': <Object>[],
          }),
        ).shake(
          assetsDir: assets.path,
          appDill: '/app.dill',
          fontManifest: [
            {
              'family': 'MaterialIcons',
              'fonts': [
                {'asset': 'fonts/MaterialIcons-Regular.otf'},
              ],
            },
            {
              'family': 'Other',
              'fonts': [
                {'asset': 'fonts/Other.ttf'},
              ],
            },
          ],
        );
        expect(material.readAsStringSync(), 'subset');
        expect(unused.lengthSync(), 64);
        expect(
          File(p.join(tmp.path, 'tools', 'font-subset.log')).readAsLinesSync(),
          ['${material.path}.subset ${material.path}|58019 57490'],
        );
        expect(
          output.messages.join('\n'),
          contains('reducing it from 4096 to 6 bytes'),
        );
      },
    );

    test('reports a failing font-subset', () async {
      final font = File(p.join(tmp.path, 'Icons.ttf'))
        ..writeAsBytesSync(List<int>.filled(32, 1));
      final failing = IconTreeShaker(
        runner: runner,
        dart: '/unused',
        constFinder: '/unused',
        fontSubset: script(
          'font-subset',
          'cat >/dev/null\necho bad >&2\nexit 2\n',
        ),
      );
      await expectLater(
        failing.subset(font.path, [1]),
        throwsA(
          isA<XcrossBuildError>().having(
            (e) => e.toString(),
            'message',
            contains('exit code 2'),
          ),
        ),
      );
      expect(font.lengthSync(), 32);
    });
  });
}
