// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/swiftpm/host_source_normalizer.dart';

import 'swiftpm_test_context.dart';

final _runtime = testSwiftPmRuntime();

void main() {
  group('SwiftPmHostSourceNormalizer.removeUnsafeFlags', () {
    test('drops append calls whose only argument is unsafeFlags (#162)', () {
      const manifest = '''
var settings = target.swiftSettings ?? []
settings.append(.enableUpcomingFeature("ExistentialAny"))
settings.append(.unsafeFlags(["-Xfrontend", "-require-explicit-sendable"]))
target.swiftSettings = settings
''';
      final result = SwiftPmHostSourceNormalizer.removeUnsafeFlags(manifest);
      expect(result, isNot(contains('unsafeFlags')));
      expect(result, isNot(contains('append()')));
      expect(
        result,
        contains('settings.append(.enableUpcomingFeature("ExistentialAny"))'),
      );
      expect(result, contains('target.swiftSettings = settings'));
    });

    test('drops optional-chained append of unsafeFlags', () {
      const manifest =
          'package.targets.first?.swiftSettings?.append(.unsafeFlags(["-x"]))\n'
          'let done = true\n';
      expect(
        SwiftPmHostSourceNormalizer.removeUnsafeFlags(manifest).trim(),
        'let done = true',
      );
    });

    test('still removes unsafeFlags list elements', () {
      const manifest =
          'swiftSettings: [.define("A"), .unsafeFlags(["-x"]), .define("B")]';
      expect(
        SwiftPmHostSourceNormalizer.removeUnsafeFlags(
          manifest,
        ).replaceAll(RegExp(r'\s+'), ' '),
        'swiftSettings: [.define("A"), .define("B")]',
      );
    });
  });

  group('SwiftPmHostSourceNormalizer.excludeUnprocessedSources', () {
    late Directory package;

    setUp(() {
      package = Directory.systemTemp.createTempSync('xcross-exclude-');
      for (final path in [
        'Sources/CxxCore/CxxCore.cpp',
        'Sources/CxxCore/repair/Repair.cpp',
        'Sources/CxxCore/repair/repair.h',
        'Sources/CxxCore/repair/LICENSE.vendored',
        'Sources/CxxCore/repair/tables/data.inc',
        'Sources/CxxCore/repair/.clang-format',
        'Sources/CxxCore/repair/Media.xcassets/Contents.json',
        'Sources/CxxCore/repair/PrivacyInfo.xcprivacy',
        'Sources/CxxCore/include/module.modulemap',
        'Sources/CxxCore/include/README',
        'Vendor/zlib/adler32.c',
        'Vendor/zlib/README',
      ]) {
        File(p.joinAll([package.path, ...path.split('/')]))
          ..createSync(recursive: true)
          ..writeAsStringSync('');
      }
    });
    tearDown(() => package.deleteSync(recursive: true));

    String exclude(String manifest) => _runtime.sourceNormalizer
        .excludeUnprocessedSources(manifest, package.path);

    test('excludes non-source files under declared source folders (#306)', () {
      expect(
        exclude(
          '.target(name: "CxxCore", sources: ["CxxCore.cpp", "repair"], '
          'resources: [.copy("repair/PrivacyInfo.xcprivacy")])',
        ),
        '.target(name: "CxxCore", exclude: ["repair/LICENSE.vendored", '
        '"repair/tables/data.inc"], sources: ["CxxCore.cpp", "repair"], '
        'resources: [.copy("repair/PrivacyInfo.xcprivacy")])',
      );
    });

    test('keeps public headers and appends to a literal exclude list', () {
      expect(
        exclude(
          '.target(name: "CxxCore", exclude: ["repair/tables"], '
          'sources: ["."])',
        ),
        '.target(name: "CxxCore", exclude: ["repair/tables", '
        '"repair/LICENSE.vendored", "repair/PrivacyInfo.xcprivacy"], '
        'sources: ["."])',
      );
      expect(
        exclude('.target(name: "Z", path: "Vendor", sources: ["zlib/"])'),
        '.target(name: "Z", path: "Vendor", exclude: ["zlib/README"], '
        'sources: ["zlib/"])',
      );
    });

    test('is stable once the files are excluded', () {
      const manifest =
          '.target(name: "CxxCore", sources: ["CxxCore.cpp", "repair"])';
      final once = exclude(manifest);
      expect(once, isNot(manifest));
      expect(exclude(once), once);
    });

    test('leaves computed lists, plain targets and comments alone', () {
      for (final manifest in [
        '.target(name: "CxxCore", sources: sources)',
        '.target(name: "CxxCore", exclude: excluded, sources: ["repair"])',
        '.target(name: "CxxCore", path: base, sources: ["repair"])',
        '.target(name: "CxxCore")',
        '// .target(name: "CxxCore", sources: ["repair"])',
      ]) {
        expect(exclude(manifest), manifest);
      }
    });
  });
}
