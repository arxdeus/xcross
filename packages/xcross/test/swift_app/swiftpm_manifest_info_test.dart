// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/composition/native_host.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/project/swiftpm_manifest_info.dart';
import 'package:xcross/src/shared/swiftpm/host_policy.dart';

import '../host_operations_fixtures.dart';

void main() {
  group('SwiftPmManifestInfo.fromDumpPackageJson', () {
    test(
      'parses products, targets, resources, dependencies, and iOS target',
      () {
        final dumpJson = jsonEncode({
          'name': 'SampleApp',
          'platforms': [
            {'platformName': 'macos', 'version': '14.0'},
            {'platformName': 'ios', 'version': '17.0'},
          ],
          'products': [
            {
              'name': 'SampleApp',
              'targets': ['SampleApp'],
              'type': {
                'library': ['automatic'],
              },
            },
            {
              'name': 'SampleDynamic',
              'targets': ['CoreKit'],
              'type': {
                'library': ['dynamic'],
              },
            },
            {
              'name': 'SampleCLI',
              'targets': ['SampleCLI'],
              'type': {'executable': null},
            },
            {
              'name': 'IgnorePlugin',
              'targets': ['MyPlugin'],
              'type': {'plugin': null},
            },
          ],
          'targets': [
            {
              'name': 'SampleApp',
              'type': 'regular',
              'path': 'Sources/App',
              'resources': [
                {
                  'path': 'Resources/Assets.xcassets',
                  'rule': {'process': <String, Object?>{}},
                },
                {
                  'path': 'Resources/data.json',
                  'rule': {'copy': <String, Object?>{}},
                },
              ],
              'dependencies': [
                {
                  'byName': ['CoreKit', null],
                },
                {
                  'target': ['Helpers', null],
                },
                {
                  'product': ['Alamofire', 'alamofire', null, null],
                },
              ],
            },
            {
              'name': 'CoreKit',
              'type': 'regular',
              'resources': const <Object?>[],
              'dependencies': const <Object?>[],
            },
            {
              'name': 'Helpers',
              'type': 'regular',
              'resources': const <Object?>[],
              'dependencies': const <Object?>[],
            },
            {
              'name': 'SampleCLI',
              'type': 'executable',
              'resources': const <Object?>[],
              'dependencies': const <Object?>[],
            },
            {
              'name': 'SampleTests',
              'type': 'test',
              'resources': const <Object?>[],
              'dependencies': const <Object?>[],
            },
            {
              'name': 'AppMacros',
              'type': 'macro',
              'resources': const <Object?>[],
              'dependencies': const <Object?>[],
            },
            {
              'name': 'MyPlugin',
              'type': 'plugin',
              'resources': const <Object?>[],
              'dependencies': const <Object?>[],
            },
            {
              'name': 'VendorFramework',
              'type': 'binary',
              'path': 'Frameworks/Vendor.xcframework',
              'resources': const <Object?>[],
              'dependencies': const <Object?>[],
            },
          ],
        });

        final info = SwiftPmManifestInfo.fromDumpPackageJson(dumpJson);
        expect(info.name, 'SampleApp');
        expect(info.iosDeploymentTarget, '17.0');
        expect(info.products, hasLength(3));
        expect(info.libraryProducts.map((p) => p.name), [
          'SampleApp',
          'SampleDynamic',
        ]);
        expect(
          info.productNamed('SampleApp')?.libraryKind,
          SwiftPmLibraryKind.automatic,
        );
        expect(
          info.productNamed('SampleDynamic')?.libraryKind,
          SwiftPmLibraryKind.dynamic,
        );
        expect(info.executableProducts.map((p) => p.name), ['SampleCLI']);

        final appTarget = info.targetNamed('SampleApp')!;
        expect(appTarget.type, SwiftPmTargetType.regular);
        expect(appTarget.path, 'Sources/App');
        expect(appTarget.resources, hasLength(2));
        expect(appTarget.resources[0].path, 'Resources/Assets.xcassets');
        expect(appTarget.resources[0].rule, SwiftPmResourceRule.process);
        expect(appTarget.resources[1].path, 'Resources/data.json');
        expect(appTarget.resources[1].rule, SwiftPmResourceRule.copy);
        expect(appTarget.dependencies, hasLength(3));
        expect(
          appTarget.dependencies[0].kind,
          SwiftPmTargetDependencyKind.byName,
        );
        expect(appTarget.dependencies[0].name, 'CoreKit');
        expect(
          appTarget.dependencies[1].kind,
          SwiftPmTargetDependencyKind.target,
        );
        expect(appTarget.dependencies[1].name, 'Helpers');
        expect(
          appTarget.dependencies[2].kind,
          SwiftPmTargetDependencyKind.product,
        );
        expect(appTarget.dependencies[2].name, 'Alamofire');
        expect(appTarget.dependencies[2].package, 'alamofire');

        expect(
          info.targetNamed('SampleCLI')?.type,
          SwiftPmTargetType.executable,
        );
        expect(info.targetNamed('SampleTests')?.type, SwiftPmTargetType.test);
        expect(info.targetNamed('AppMacros')?.type, SwiftPmTargetType.macro);
        expect(info.targetNamed('MyPlugin')?.type, SwiftPmTargetType.plugin);
        expect(
          info.targetNamed('VendorFramework')?.type,
          SwiftPmTargetType.binary,
        );
        expect(
          info.targetNamed('VendorFramework')?.path,
          'Frameworks/Vendor.xcframework',
        );
      },
    );

    test('rejects invalid JSON or missing name', () {
      expect(
        () => SwiftPmManifestInfo.fromDumpPackageJson('{not json'),
        throwsA(isA<XcrossError>()),
      );
      expect(
        () => SwiftPmManifestInfo.fromDumpPackageJson('[]'),
        throwsA(isA<XcrossError>()),
      );
      expect(
        () => SwiftPmManifestInfo.fromDumpPackageJson('{"products": []}'),
        throwsA(isA<XcrossError>()),
      );
    });
  });

  group('parseManifestFallback', () {
    test(
      'extracts name, .iOS(.vXX), library/executable products, and targets',
      () {
        const manifest = r'''
// swift-tools-version: 6.0
import PackageDescription

// .library(name: "CommentedOut", targets: ["CommentedOut"])
/* .iOS(.v12) */
let ignoredText = ".executable(name: \"InString\", targets: [\"X\"])"

let package = Package(
    name: "MySwiftApp",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "MySwiftApp", targets: ["MySwiftApp"]),
        .library(name: "WidgetExt", type: .dynamic, targets: ["WidgetExt"]),
        .executable(name: "ToolApp", targets: ["ToolApp"]),
    ],
    targets: [
        .target(
            name: "MySwiftApp",
            dependencies: [
                "SharedCore",
                .target(name: "NestedDepTarget"),
                .product(name: "Logging", package: "swift-log"),
            ],
            path: "Sources/App",
            resources: [
                .process("Media.xcassets"),
                .copy("Config.json"),
            ]
        ),
        .target(name: "WidgetExt"),
        .executableTarget(name: "ToolApp"),
        .target(name: "SharedCore"),
        .target(name: "NestedDepTarget"),
        .testTarget(name: "MySwiftAppTests", dependencies: ["MySwiftApp"]),
        .binaryTarget(name: "Vendor", path: "Vendor.xcframework"),
    ]
)
''';

        final info = parseManifestFallback(manifest);
        expect(info.name, 'MySwiftApp');
        expect(info.iosDeploymentTarget, '17.0');
        expect(
          info.products.map((p) => (p.name, p.kind, p.libraryKind)).toList(),
          [
            (
              'MySwiftApp',
              SwiftPmProductKind.library,
              SwiftPmLibraryKind.automatic,
            ),
            (
              'WidgetExt',
              SwiftPmProductKind.library,
              SwiftPmLibraryKind.dynamic,
            ),
            ('ToolApp', SwiftPmProductKind.executable, null),
          ],
        );
        expect(info.targets.map((t) => (t.name, t.type)).toList(), [
          ('MySwiftApp', SwiftPmTargetType.regular),
          ('WidgetExt', SwiftPmTargetType.regular),
          ('ToolApp', SwiftPmTargetType.executable),
          ('SharedCore', SwiftPmTargetType.regular),
          ('NestedDepTarget', SwiftPmTargetType.regular),
          ('MySwiftAppTests', SwiftPmTargetType.test),
          ('Vendor', SwiftPmTargetType.binary),
        ]);
        final appTarget = info.targetNamed('MySwiftApp')!;
        expect(appTarget.path, 'Sources/App');
        expect(appTarget.resources.map((r) => (r.path, r.rule)).toList(), [
          ('Media.xcassets', SwiftPmResourceRule.process),
          ('Config.json', SwiftPmResourceRule.copy),
        ]);
        expect(appTarget.dependencies.map((d) => (d.kind, d.name)).toList(), [
          (SwiftPmTargetDependencyKind.byName, 'SharedCore'),
          (SwiftPmTargetDependencyKind.target, 'NestedDepTarget'),
          (SwiftPmTargetDependencyKind.product, 'Logging'),
        ]);
      },
    );

    test('supports string and minor-version .iOS deployment targets', () {
      const manifestWithString = '''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "StringTarget",
    platforms: [.iOS("16.4")]
)
''';
      expect(
        parseManifestFallback(manifestWithString).iosDeploymentTarget,
        '16.4',
      );

      const manifestWithUnderscore = '''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "MinorTarget",
    platforms: [.iOS(.v15_2)]
)
''';
      expect(
        parseManifestFallback(manifestWithUnderscore).iosDeploymentTarget,
        '15.2',
      );
    });

    test('throws XcrossError when Package(name:) is missing', () {
      expect(
        () => parseManifestFallback('// no package declaration'),
        throwsA(isA<XcrossError>()),
      );
    });

    test(
      'parses exact swift package init --type executable output and commented manifests',
      () {
        const initExecutableManifest = '''
// swift-tools-version: 6.3
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "DemoExec",
    targets: [
        // Targets are the basic building blocks of a package, defining a module or a test suite.
        // Targets can depend on other targets in this package and products from dependencies.
        .executableTarget(
            name: "DemoExec"
        ),
        .testTarget(
            name: "DemoExecTests",
            dependencies: ["DemoExec"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
''';

        final execInfo = parseManifestFallback(initExecutableManifest);
        expect(execInfo.name, 'DemoExec');
        expect(execInfo.products, isEmpty);
        expect(execInfo.targets.map((t) => (t.name, t.type)).toList(), [
          ('DemoExec', SwiftPmTargetType.executable),
          ('DemoExecTests', SwiftPmTargetType.test),
        ]);
        expect(execInfo.executableTargets.single.name, 'DemoExec');
        expect(
          execInfo.targetNamed('DemoExecTests')!.dependencies.single.name,
          'DemoExec',
        );

        const heavilyCommented = '''
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    /* leading arg comment */
    name /* inline */ : /* before value */ "CommentedApp", // trailing )
    platforms: [
        // iOS target
        .iOS(.v17),
    ],
    products: [
        // App product
        .library(
            // product name
            name: "CommentedApp",
            /* targets list */
            targets: [
                // primary target
                "CommentedApp",
            ]
        ),
        /* executable helper */
        .executable(name: "Helper", targets: ["Helper"]) // trailing )
    ],
    targets: [
        // main target
        .target(
            name: "CommentedApp",
            dependencies: [
                // string dep with URL-like text preserved inside literal
                "CoreKit",
                /* nested /* block */ comment */
                .target(name: "LocalMod"),
                // external product
                .product(name: "Log", package: "swift-log"),
            ],
            resources: [
                // asset catalog
                .process("Assets.xcassets"), // trailing )
                /* raw data */
                .copy("http://example.com/config.json"),
            ]
        ),
        .executableTarget(name: "Helper"),
    ]
)
''';

        final commentedInfo = parseManifestFallback(heavilyCommented);
        expect(commentedInfo.name, 'CommentedApp');
        expect(commentedInfo.iosDeploymentTarget, '17.0');
        expect(commentedInfo.products.map((p) => (p.name, p.kind)).toList(), [
          ('CommentedApp', SwiftPmProductKind.library),
          ('Helper', SwiftPmProductKind.executable),
        ]);
        final mainTarget = commentedInfo.targetNamed('CommentedApp')!;
        expect(
          mainTarget.dependencies.map((d) => (d.kind, d.name, d.package)),
          [
            (SwiftPmTargetDependencyKind.byName, 'CoreKit', null),
            (SwiftPmTargetDependencyKind.target, 'LocalMod', null),
            (SwiftPmTargetDependencyKind.product, 'Log', 'swift-log'),
          ],
        );
        expect(mainTarget.resources.map((r) => (r.path, r.rule)), [
          ('Assets.xcassets', SwiftPmResourceRule.process),
          ('http://example.com/config.json', SwiftPmResourceRule.copy),
        ]);
      },
    );
  });

  group('SwiftPmManifestInspector', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('manifest-inspector-test-');
    });

    tearDown(() => root.deleteSync(recursive: true));

    test('runs dump-package via hostPolicy and falls back on failure', () async {
      File(p.join(root.path, 'Package.swift')).writeAsStringSync('''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "FallbackApp",
    platforms: [.iOS(.v17)],
    products: [.library(name: "FallbackApp", targets: ["FallbackApp"])],
    targets: [.target(name: "FallbackApp")]
)
''');

      final host = detectPlatformHost();
      final runner = fixtureRunner(host, log: fixtureLog());
      final policy = FakeHostPolicy();

      final recordedCalls = <(String, List<String>, String?)>[];
      final successInspector = SwiftPmManifestInspector(
        runner: runner,
        hostPolicy: policy,
        runProcess: (executable, arguments, {workingDirectory}) async {
          recordedCalls.add((executable, arguments, workingDirectory));
          return const CapturedProcess(
            0,
            '{"name":"DumpApp","platforms":[{"platformName":"ios","version":"18.0"}],"products":[],"targets":[]}',
            '',
          );
        },
      );

      final dumped = await successInspector.dumpPackage(root.path);
      expect(dumped.name, 'DumpApp');
      expect(dumped.iosDeploymentTarget, '18.0');
      expect(recordedCalls, hasLength(1));
      expect(recordedCalls.single.$1, 'swift-package');
      expect(recordedCalls.single.$2, ['dump-package']);
      expect(recordedCalls.single.$3, root.path);

      final warnings = <String>[];
      final failingInspector = SwiftPmManifestInspector(
        runner: runner,
        hostPolicy: policy,
        runProcess: (executable, arguments, {workingDirectory}) async =>
            const CapturedProcess(1, '', 'swift-package missing'),
      );
      await expectLater(
        failingInspector.dumpPackage(root.path),
        throwsA(isA<XcrossError>()),
      );
      final fallback = await failingInspector.inspectWithFallback(
        root.path,
        warn: warnings.add,
      );
      expect(fallback.name, 'FallbackApp');
      expect(fallback.iosDeploymentTarget, '17.0');
      expect(warnings, hasLength(1));
    });
  });
}

final class FakeHostPolicy implements SwiftPmHostPolicy {
  @override
  String get packageTool => 'swift-package';

  @override
  List<String> get packagePrefix => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
