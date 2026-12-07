// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:path/path.dart' as p;

import 'package:test/test.dart';
import 'package:xcross/src/shared/errors/build_error.dart';
import 'package:xcross/src/shared/flutter/project/dart_defines_reader.dart';

void main() {
  group('DartDefines.mergeDartDefines', () {
    late Directory tmp;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('xcross_dart_defines-');
    });

    tearDown(() => tmp.delete(recursive: true));

    Future<String> writeFile(String name, String content) async {
      final path = p.join(tmp.path, name);
      await File(path).writeAsString(content);
      return path;
    }

    test('mergeDartDefines([], []) returns an empty list', () async {
      expect(
        await DartDefinesReader(
          LinuxHost().fileSystem,
          p.context,
        ).mergeDartDefines([], []),
        isEmpty,
      );
    });

    test(
      testOn: '!windows',

      'reads a .json object into KEY=VALUE strings, preserving key order',
      () async {
        final path = await writeFile('defines.json', '{"A": 1, "B": 2}');

        expect(
          await DartDefinesReader(
            LinuxHost().fileSystem,
            p.context,
          ).mergeDartDefines([path], []),
          ['A=1', 'B=2'],
        );
      },
    );

    // jsonDecode gives a Dart bool; the merge uses Dart's toString (not
    // jsonEncode), so a JSON boolean must come out as the bare word `true`.
    test(
      testOn: '!windows',
      'renders JSON boolean values via Dart toString, not JSON',
      () async {
        final path = await writeFile('defines.json', '{"FLAG": true}');

        expect(
          await DartDefinesReader(
            LinuxHost().fileSystem,
            p.context,
          ).mergeDartDefines([path], []),
          ['FLAG=true'],
        );
      },
    );

    test(
      testOn: '!windows',

      'parses env-style files, skipping comments/blanks/no-equals lines',
      () async {
        final path = await writeFile(
          'defines.env',
          'K1=V1\n# comment\n\nK2=V2=extra=stuff\nNOEQUALS\n',
        );

        expect(
          await DartDefinesReader(
            LinuxHost().fileSystem,
            p.context,
          ).mergeDartDefines([path], []),
          ['K1=V1', 'K2=V2=extra=stuff'],
        );
      },
    );

    test(
      testOn: '!windows',
      'trims surrounding whitespace but keeps the line verbatim',
      () async {
        final path = await writeFile('defines.env', '   K3=V3   \n');

        expect(
          await DartDefinesReader(
            LinuxHost().fileSystem,
            p.context,
          ).mergeDartDefines([path], []),
          ['K3=V3'],
        );
      },
    );

    // Extension check only special-cases `.json`; anything else (even a
    // non-`.env` extension) falls through to env-style line parsing as long
    // as the content doesn't start with `{`.
    test(
      testOn: '!windows',

      'treats a non-.json, non-{ file as env-style regardless of extension',
      () async {
        final path = await writeFile('defines.txt', 'X=1\n');

        expect(
          await DartDefinesReader(
            LinuxHost().fileSystem,
            p.context,
          ).mergeDartDefines([path], []),
          ['X=1'],
        );
      },
    );

    test(
      testOn: '!windows',

      'emits all file entries (in order) before explicit entries, without deduping',
      () async {
        final file1 = await writeFile('file1.env', 'K=fromFile1\n');
        final file2 = await writeFile('file2.env', 'K=fromFile2\n');

        expect(
          await DartDefinesReader(
            LinuxHost().fileSystem,
            p.context,
          ).mergeDartDefines([file1, file2], ['K=explicit']),
          ['K=fromFile1', 'K=fromFile2', 'K=explicit'],
        );
      },
    );

    test(
      'preserves explicit-only entries unsorted and undeduplicated',
      () async {
        expect(
          await DartDefinesReader(
            LinuxHost().fileSystem,
            p.context,
          ).mergeDartDefines([], ['B=2', 'A=1', 'A=1']),
          ['B=2', 'A=1', 'A=1'],
        );
      },
    );

    test('throws FlutterBuildError when a file is missing', () async {
      final path = p.join(tmp.path, 'does_not_exist.json');

      await expectLater(
        DartDefinesReader(
          LinuxHost().fileSystem,
          p.context,
        ).mergeDartDefines([path], []),
        throwsA(
          isA<XcrossBuildError>().having(
            (e) => e.message,
            'message',
            contains('file not found'),
          ),
        ),
      );
    });

    test(
      testOn: '!windows',

      'throws FlutterBuildError when a .json file is not a JSON object',
      () async {
        final path = await writeFile('defines.json', '[1, 2, 3]');

        await expectLater(
          DartDefinesReader(
            LinuxHost().fileSystem,
            p.context,
          ).mergeDartDefines([path], []),
          throwsA(
            isA<XcrossBuildError>().having(
              (e) => e.message,
              'message',
              contains('is not a JSON object'),
            ),
          ),
        );
      },
    );
  });
}
