// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/cocoapods/pod_module_maps.dart';

import '../support/test_file_system.dart';

void main() {
  test('recognizes module maps clang cannot tokenize', () {
    for (final (map, parsable) in [
      ('framework module gRPC-Core { export * }', false),
      ('framework module gRPC-C++ {\n  umbrella header "a.h"\n}', false),
      ('module A { module B-C { header "b.h" } }', false),
      ('module 3D { header "a.h" }', false),
      ('module A { use B-C }', false),
      ('// gRPC-C++\nmodule A { header "a-b/c+d.h" /* x-y */ export * }', true),
      ('module "gRPC-C++" { export * }', true),
      ('module A [system] [extern_c] { requires !cplusplus, objc }', true),
      ('module A.B { config_macros [exhaustive] X, Y }', true),
      ('extern module A "../a-b/module.modulemap"\n', true),
      ('', true),
    ]) {
      expect(isParsableModuleMap(map), parsable, reason: map);
    }
  });

  group('mergeInferredSubmodules', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('pod maps '));
    tearDown(() => root.deleteSync(recursive: true));

    String merge(String map, Map<String, String> headers) {
      final staged = <String, String>{};
      headers.forEach((name, content) {
        final file = File(p.join(root.path, 'src', p.joinAll(name.split('/'))))
          ..createSync(recursive: true)
          ..writeAsStringSync(content);
        staged[name] = file.path;
      });
      return mergeInferredSubmodules(
        map,
        module: 'Kit',
        staged: staged,
        fileSystem: const IoFileSystem(longPathPrefix: true),
        paths: p.context,
      );
    }

    const map = '''
module Kit {
  umbrella header "Kit.h"
  export *
  module * { export * }
}
''';

    test('keeps only headers the umbrella does not reach textual', () {
      final result = merge(map, {
        'Kit.h': '#import "A.h"\n#import <Kit/B.h>\n  # include <C.h>\n',
        'A.h': '#import "nested/D.h"',
        'B.h': '#import <Other/Internal.h>\n// #import "Internal.h"\n',
        'C.h': '#import "Kit.h"',
        'nested/D.h': '#import "E.h"',
        'nested/E.h': '',
        'Internal.h': '#import "A.h"',
        'nested/F.h': '',
      });
      expect(result, isNot(contains('module *')));
      expect(result, contains('export *'));
      expect(
        RegExp('textual header "(.*)"').allMatches(result).map((m) => m[1]),
        ['Internal.h', 'nested/F.h'],
      );
    });
    test('follows private headers that are not staged', () {
      File(p.join(root.path, 'src', 'Private.h'))
        ..createSync(recursive: true)
        ..writeAsStringSync('#import "A.h"');
      expect(
        merge(map, {'Kit.h': '#import "Private.h"', 'A.h': ''}),
        isNot(contains('textual')),
      );
    });
    test('leaves explicitly declared headers alone', () {
      final result = merge(
        '''
module Kit {
  umbrella header "Kit.h"
  explicit module * [system] {
    export *
  } // rest
  explicit module Private { header "P.h" }
}
''',
        {'Kit.h': '', 'P.h': ''},
      );
      expect(result, isNot(contains('module *')));
      expect(result, isNot(contains('textual')));
      expect(result, contains('explicit module Private { header "P.h" }'));
    });
    test('does not touch other maps', () {
      for (final other in [
        'module Kit { umbrella header "Kit.h" export * }',
        'module Kit { umbrella "Headers" module * { export * } }',
        'module Kit { umbrella header "Gone.h" module * { export * } }',
        'module Kit { header "Kit.h" }',
      ]) {
        expect(merge(other, {'Kit.h': '', 'A.h': ''}), other);
      }
    });
  });
}
