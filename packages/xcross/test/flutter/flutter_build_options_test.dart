// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/errors/build_error.dart';
import 'package:xcross/src/shared/flutter/flutter_build_options_resolver.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/flutter/project/dart_defines_reader.dart';

void main() {
  test('defaults to debug; precompiled modes need a device target', () {
    const device = FlutterBuildOptions();
    expect(device.buildMode, FlutterBuildMode.debug);
    expect(
      () => device.validate(supportsPrecompiledModes: false),
      returnsNormally,
    );
    for (final mode in [FlutterBuildMode.profile, FlutterBuildMode.release]) {
      final options = FlutterBuildOptions(buildMode: mode);
      expect(
        () => options.validate(supportsPrecompiledModes: true),
        returnsNormally,
      );
      expect(
        () => options.validate(supportsPrecompiledModes: false),
        throwsA(
          isA<XcrossBuildError>().having(
            (e) => e.message,
            'message',
            contains('not supported for simulators'),
          ),
        ),
      );
    }
  });

  test('--obfuscate needs --split-debug-info, and both need AOT', () {
    expect(
      () => const FlutterBuildOptions(
        buildMode: FlutterBuildMode.release,
        obfuscate: true,
      ).validate(supportsPrecompiledModes: true),
      throwsA(isA<XcrossBuildError>()),
    );
    expect(
      () => const FlutterBuildOptions(
        buildMode: FlutterBuildMode.release,
        obfuscate: true,
        splitDebugInfo: 'symbols',
      ).validate(supportsPrecompiledModes: true),
      returnsNormally,
    );
    expect(
      () => const FlutterBuildOptions(
        splitDebugInfo: 'symbols',
      ).validate(supportsPrecompiledModes: true),
      throwsA(isA<XcrossBuildError>()),
    );
  });

  test('shakes icons only for precompiled builds that allow it, like flutter '
      'build', () {
    expect(const FlutterBuildOptions().shakesIcons, isFalse);
    expect(
      const FlutterBuildOptions(
        buildMode: FlutterBuildMode.release,
      ).shakesIcons,
      isTrue,
    );
    expect(
      const FlutterBuildOptions(
        buildMode: FlutterBuildMode.profile,
      ).shakesIcons,
      isTrue,
    );
    expect(
      const FlutterBuildOptions(
        buildMode: FlutterBuildMode.release,
        treeShakeIcons: false,
      ).shakesIcons,
      isFalse,
    );
  });

  group('FlutterBuildOptions.resolve', () {
    late Directory tmp;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('xcross_build_options-');
    });

    tearDown(() => tmp.delete(recursive: true));

    Future<String> writeJsonDefine(String content) async {
      final path = p.join(tmp.path, 'defines.json');
      await File(path).writeAsString(content);
      return path;
    }

    test(
      testOn: '!windows',
      'wires dart-define-from-file (first) and --dart-define (last), and '
      'passes through the other fields',
      () async {
        final fromFilePath = await writeJsonDefine('{"FROM_FILE": 1}');

        final options =
            await FlutterBuildOptionsResolver(
              DartDefinesReader(LinuxHost().fileSystem, p.context),
            ).resolve(
              target: 'lib/other.dart',
              dartDefine: ['EXPLICIT=2'],
              dartDefineFromFile: [fromFilePath],
              pub: false,
              buildName: '2.0.0',
              buildNumber: '42',
              flavor: 'dev',
            );

        expect(options.target, 'lib/other.dart');
        expect(options.dartDefines, ['FROM_FILE=1', 'EXPLICIT=2']);
        expect(options.pub, isFalse);
        expect(options.buildName, '2.0.0');
        expect(options.buildNumber, '42');
        expect(options.flavor, 'dev');
      },
    );

    test('defaults buildName/buildNumber/flavor to null and dartDefines to '
        'empty when omitted', () async {
      final options =
          await FlutterBuildOptionsResolver(
            DartDefinesReader(LinuxHost().fileSystem, p.context),
          ).resolve(
            target: 'lib/main.dart',
            dartDefine: [],
            dartDefineFromFile: [],
            pub: true,
          );

      expect(options.target, 'lib/main.dart');
      expect(options.pub, isTrue);
      expect(options.buildName, isNull);
      expect(options.buildNumber, isNull);
      expect(options.flavor, isNull);
      expect(options.dartDefines, isEmpty);
    });

    test(
      'carries an explicit-only dartDefine list through untouched',
      () async {
        final options =
            await FlutterBuildOptionsResolver(
              DartDefinesReader(LinuxHost().fileSystem, p.context),
            ).resolve(
              target: 'lib/main.dart',
              dartDefine: ['A=1'],
              dartDefineFromFile: [],
              pub: true,
            );

        expect(options.dartDefines, ['A=1']);
      },
    );

    test(
      testOn: '!windows',
      'carries a dartDefineFromFile-only list through merged',
      () async {
        final fromFilePath = await writeJsonDefine('{"A": 1, "B": 2}');

        final options =
            await FlutterBuildOptionsResolver(
              DartDefinesReader(LinuxHost().fileSystem, p.context),
            ).resolve(
              target: 'lib/main.dart',
              dartDefine: [],
              dartDefineFromFile: [fromFilePath],
              pub: true,
            );

        expect(options.dartDefines, ['A=1', 'B=2']);
      },
    );
  });
}
