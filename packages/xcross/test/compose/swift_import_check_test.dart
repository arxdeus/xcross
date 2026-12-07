// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/compose/project/kmp_project.dart';
import 'package:xcross/src/shared/compose/swift/swift_import.dart';
import 'package:xcross/src/shared/compose/swift/swift_import_check.dart';

import '../apple/support/native_test_file_system.dart';

void main() {
  late Directory root;
  late String bundle;
  late String sdk;

  setUp(() {
    root = Directory.systemTemp.createTempSync('swift_check_');
    bundle = p.join(root.path, 'bundle');
    sdk = p.join(bundle, 'sdk');
    Directory(
      p.join(sdk, 'System/Library/Frameworks/UIKit.framework/Modules'),
    ).createSync(recursive: true);
  });
  tearDown(() => root.deleteSync(recursive: true));

  KmpProject project(List<SwiftImport> imports) => KmpProject(
    root: '/proj',
    modulePath: '/proj/shared',
    moduleName: 'shared',
    baseName: 'Shared',
    entryKind: KmpEntryKind.swiftApp,
    bundleId: 'a.b',
    appName: 'A',
    swiftImports: imports,
  );

  List<UnresolvedSwiftImport> check(KmpProject project) =>
      unresolvedSwiftImports(
        project,
        swiftModuleIndexFor(
          files: const NativeTestFileSystem(),
          sdkPath: sdk,
          darwinSdkBundle: bundle,
          platformSdkName: 'iphoneos',
          baseName: project.baseName,
        ),
      );

  test('reports missing modules sorted with first use', () {
    final proj = project([
      const SwiftImport('Zed', path: '/proj/iosApp/B.swift', line: 4),
      const SwiftImport('UIKit', path: '/proj/iosApp/B.swift', line: 1),
      const SwiftImport('Alpha', path: '/proj/iosApp/A.swift', line: 2),
      const SwiftImport('Alpha', path: '/proj/iosApp/C.swift', line: 9),
    ]);
    final result = check(proj);
    expect(result.map((u) => u.module), ['Alpha', 'Zed']);
    expect(result.first.firstUse.line, 2);
    expect(formatUnresolvedSwiftImports(proj, result), [
      '  - Alpha (imported at ${p.join('iosApp', 'A.swift')}:2)',
      '  - Zed (imported at ${p.join('iosApp', 'B.swift')}:4)',
    ]);
  });

  test('ignores conditional imports and the framework base name', () {
    final proj = project([
      const SwiftImport(
        'Ghost',
        path: '/proj/a.swift',
        line: 1,
        conditional: true,
      ),
      const SwiftImport('Shared', path: '/proj/a.swift', line: 2),
      const SwiftImport('UIKit', path: '/proj/a.swift', line: 3),
    ]);
    expect(check(proj), isEmpty);
  });

  test('tells which module to import instead of an implementation detail', () {
    File(
        p.join(
          sdk,
          'System/Library/Frameworks/SwiftUICore.framework/Modules/'
          'SwiftUICore.swiftmodule/arm64e-apple-ios.swiftinterface',
        ),
      )
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '// swift-module-flags-ignorable: -public-module-name SwiftUI\n',
      );
    final proj = project([
      const SwiftImport('SwiftUICore', path: '/proj/iosApp/A.swift', line: 3),
    ]);
    final result = check(proj);
    expect(result.single.publicModule, 'SwiftUI');
    final expected =
        '  - SwiftUICore (imported at ${p.join('iosApp', 'A.swift')}:3): '
        'implementation detail of SwiftUI, import SwiftUI instead';
    expect(formatUnresolvedSwiftImports(proj, result), [expected]);
  });
}
