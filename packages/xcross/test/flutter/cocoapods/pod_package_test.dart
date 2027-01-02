// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_package.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_spec.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/plugins/plugin_class_availability_scanner.dart';

import '../../support/mach_o_fixture.dart';
import '../../support/test_file_system.dart';

void main() {
  late Directory root;
  late String destination;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('pod_package');
    destination = p.join(root.path, 'out');
  });
  tearDown(() => root.delete(recursive: true));
  void source(String path, String content) {
    final file = File(p.join(root.path, path));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
  }

  String read(String path) =>
      File(p.join(destination, path)).readAsStringSync();
  Future<void> generate(PodSpec spec, {List<String> deps = const []}) =>
      writePodPackage(
        fileSystem: const IoFileSystem(longPathPrefix: true),
        pod: (spec: spec, root: root.path),
        packageName: 'test_plugin',
        destination: destination,
        dependencyPackages: deps,
        pluginClass: 'TestPlugin',
      );

  test(
    'Swift package separates product, module and local dependency names',
    () async {
      source('Classes/Test.swift', 'import Flutter');
      await generate(
        const PodSpec(
          name: 'Test',
          moduleName: 'Custom',
          swiftVersion: '5.9',
          sourceFiles: ['Classes/*.swift'],
          deploymentTarget: '13.0',
          xcconfig: {
            'SWIFT_ACTIVE_COMPILATION_CONDITIONS': r'$(inherited) FEATURE',
          },
        ),
        deps: ['common_core'],
      );
      final manifest = read('Package.swift');
      expect(
        manifest,
        contains('.library(name: "test-plugin", targets: ["Custom"])'),
      );
      expect(
        manifest,
        contains('.package(name: "common_core", path: "../common_core")'),
      );
      expect(
        manifest,
        contains('.product(name: "common-core", package: "common_core")'),
      );
      expect(manifest, isNot(contains('Flutter')));
      expect(manifest, contains('.iOS("13.0")'));
      expect(manifest, contains('swiftLanguageVersions: [.version("5")]'));
      expect(manifest, contains('.define("FEATURE")'));
      expect(read('Sources/Custom/src/Classes/Test.swift'), 'import Flutter');
    },
  );
  test(
    'Clang exports mapped public headers, not private or excluded files',
    () async {
      source('Classes/API/Plugin.h', '#include "../Internal.h"');
      source('Classes/Internal.h', '');
      source('Classes/Old.m', '');
      source('Classes/Test.m', '#import <Test/API/Plugin.h>');
      await generate(
        const PodSpec(
          name: 'Test',
          sourceFiles: ['Classes/**/*'],
          excludeFiles: ['Classes/Old.m'],
          privateHeaders: ['Classes/Internal.h'],
          headerMappingsDir: 'Classes',
          requiresArc: false,
          compilerFlags: ['-Wall -Wextra'],
          xcconfig: {
            'GCC_PREPROCESSOR_DEFINITIONS':
                r'$(inherited) FEATURE=1 LIBRARY_NAME=\"fcm\"',
          },
          frameworks: ['UIKit'],
          weakFrameworks: ['StoreKit'],
          libraries: ['z'],
        ),
      );
      final manifest = read('Package.swift');
      for (final value in [
        '-fno-objc-arc',
        '"-Wall", "-Wextra"',
        '-DFEATURE=1',
        r'"-DLIBRARY_NAME=\"fcm\""',
        'COCOAPODS',
        '.linkedFramework("UIKit")',
        '-weak_framework',
        'StoreKit',
        '.linkedLibrary("z")',
      ]) {
        expect(manifest, contains(value));
      }
      expect(
        read('Sources/Test/include/Test/API/Plugin.h'),
        contains('src/Classes/API/Plugin.h'),
      );
      final map = read('Sources/Test/include/module.modulemap');
      expect(map, contains('module Test {'));
      expect(map, contains('Plugin.h'));
      expect(map, isNot(contains('Internal.h')));
      expect(
        File(
          p.join(destination, 'Sources/Test/src/Classes/Old.m'),
        ).existsSync(),
        isFalse,
      );
    },
  );
  for (final type in [
    'id<FlutterPluginRegistrar>',
    'NSObject<FlutterPluginRegistrar>*',
  ]) {
    test(
      'classic ObjC shim ($type) becomes a Swift registration alias',
      () async {
        source('Classes/TestPlugin.h', '');
        source('Classes/TestPlugin.m', '''
#import <Test/Test-Swift.h>
@implementation TestPlugin
+ (void)registerWithRegistrar:($type)registrar {
  [SwiftTestPlugin registerWithRegistrar:registrar];
}
@end''');
        source(
          'Classes/SwiftTestPlugin.swift',
          '@available(iOS 16.0, *)\npublic class SwiftTestPlugin {}',
        );
        await generate(const PodSpec(name: 'Test', sourceFiles: ['Classes/*']));
        expect(
          read('Sources/Test/PodExports.swift'),
          contains('public typealias TestPlugin = SwiftTestPlugin'),
        );
        expect(
          read('Sources/Test/PodExports.swift'),
          contains('@_exported import Flutter'),
        );
        expect(
          read('Sources/Test/PodExports.swift'),
          contains('@available(iOS 16.0, *)'),
        );
        final scanner = PluginClassAvailabilityScanner('TestPlugin')
          ..scan(
            File(p.join(destination, 'Sources', 'Test', 'PodExports.swift')),
          );
        expect(scanner.requiredVersion, '16.0');
        expect(read('Package.swift'), isNot(contains('TestObjC')));
      },
    );
  }
  test('mixed Swift and Clang compile as dependent targets', () async {
    source('Classes/helper.h', 'int helper(void);');
    source(
      'Classes/helper.c',
      '#include <Test/helper.h>\nint helper(void){return 1;}',
    );
    source('Classes/Test.swift', 'public let value = helper()');
    await generate(
      const PodSpec(
        name: 'Test',
        swiftVersion: '6.0',
        sourceFiles: ['Classes/*'],
      ),
    );
    expect(
      read('Package.swift'),
      contains('swiftLanguageVersions: [.version("6")]'),
    );
    expect(
      read('Package.swift'),
      contains('.target(name: "Test", dependencies: ["TestObjC"]'),
    );
    expect(
      read('Sources/Test/PodExports.swift'),
      contains('@_exported import TestObjC'),
    );
    if (Platform.environment['XCROSS_TEST_SWIFT_BUILD'] == '1') {
      final result = await Process.run('swift', [
        'build',
      ], workingDirectory: destination);
      expect(result.exitCode, 0, reason: '${result.stdout} ${result.stderr}');
    }
  });
  test('blocks driver options from podspecs and xcconfig', () async {
    source('Classes/Test.m', '');
    for (final spec in [
      const PodSpec(
        name: 'Test',
        sourceFiles: ['Classes/*'],
        compilerFlags: ['-Xclang -load'],
      ),
      const PodSpec(
        name: 'Test',
        sourceFiles: ['Classes/*'],
        xcconfig: {'OTHER_CFLAGS': '@options'},
      ),
      const PodSpec(name: 'Test', weakFrameworks: ['-plugin']),
      const PodSpec(
        name: 'Test',
        sourceFiles: ['Classes/*'],
        compilerFlags: ['-Wl,-option'],
      ),
    ]) {
      await expectLater(generate(spec), throwsA(isA<FlutterBuildError>()));
    }
  });
  test('binary-only pod stages a local XCFramework', () async {
    source('Vendor/Test.xcframework/Info.plist', 'plist');
    await generate(
      const PodSpec(name: 'Test', vendoredFrameworks: ['Vendor/*.xcframework']),
    );
    expect(
      read('Package.swift'),
      contains(
        '.binaryTarget(name: "Test", path: "Frameworks/Test.xcframework")',
      ),
    );
    expect(read('Frameworks/Test.xcframework/Info.plist'), 'plist');
  });
  test('vendored framework is staged as an XCFramework', () async {
    source('Vendor/Test.framework/Headers/Test.h', '// header');
    source('Vendor/Test.framework/Info.plist', 'framework plist');
    final arm64 = machO(platform: 2);
    File(p.join(root.path, 'Vendor/Test.framework/Test')).writeAsBytesSync(
      universal([
        (x86CpuType, machO(cpuType: x86CpuType)),
        (armCpuType, arm64),
      ]),
    );
    await generate(
      const PodSpec(name: 'Test', vendoredFrameworks: ['Vendor/*.framework']),
    );
    expect(
      read('Package.swift'),
      contains(
        '.binaryTarget(name: "Test", path: "Frameworks/Test.xcframework")',
      ),
    );
    const base = 'Frameworks/Test.xcframework';
    const framework = '$base/ios-arm64/Test.framework';
    expect(read('$base/Info.plist'), contains('<string>ios-arm64</string>'));
    expect(read('$framework/Headers/Test.h'), '// header');
    expect(read('$framework/Info.plist'), 'framework plist');
    expect(
      File(p.join(destination, framework, 'Test')).readAsBytesSync(),
      arm64,
    );
  });
  test('unusable vendored frameworks have pod diagnostics', () async {
    source('Empty/Test.framework/Info.plist', '');
    source('Intel/Test.framework/Info.plist', '');
    File(
      p.join(root.path, 'Intel/Test.framework/Test'),
    ).writeAsBytesSync(machO(cpuType: x86CpuType));
    source('Twice/A/Test.xcframework/Info.plist', '');
    source('Twice/B/Test.xcframework/Info.plist', '');
    for (final (pattern, message) in [
      ('Empty/*.framework', 'Test.framework/Test.'),
      ('Intel/*.framework', 'no arm64 slice'),
      ('Twice/*/*.xcframework', 'more than one vendored framework'),
    ]) {
      await expectLater(
        generate(PodSpec(name: 'Test', vendoredFrameworks: [pattern])),
        throwsA(
          isA<FlutterBuildError>().having(
            (e) => e.message,
            'message',
            contains(message),
          ),
        ),
      );
    }
  });
  test(
    'missing sources and unsupported binary inputs have pod diagnostics',
    () async {
      for (final spec in [
        const PodSpec(name: 'Test'),
        const PodSpec(name: 'Test', sourceFiles: ['Missing/*']),
        const PodSpec(name: 'Test', vendoredLibraries: ['lib.a']),
      ]) {
        await expectLater(
          generate(spec),
          throwsA(
            isA<FlutterBuildError>().having(
              (e) => e.message,
              'message',
              contains('Test'),
            ),
          ),
        );
      }
    },
  );
}
