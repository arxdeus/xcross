// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/cocoapods/pod_products.dart';
import 'package:xcross/src/shared/compose/swiftpm/host_package_link.dart';
import 'package:xcross/src/shared/compose/swiftpm/swift_package_model.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';

import '../apple/support/native_test_file_system.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('xcross-hostpkg-'));
  tearDown(() => tmp.deleteSync(recursive: true));
  const files = NativeTestFileSystem();

  File write(String relative, String content) =>
      File(p.join(tmp.path, relative))
        ..createSync(recursive: true)
        ..writeAsStringSync(content);

  test('swiftcArguments: modules, every module map, binary frameworks, '
      'then the aggregate library', () {
    const maps = ['/c/a/module.modulemap', '/c/b/module.modulemap'];
    const link = HostPackageLink(
      productName: 'AppPackageDependencies',
      libraryPath: '/d/libAppPackageDependencies.dylib',
      modulesDir: '/d/Modules',
      moduleMapFiles: maps,
      frameworkSearchPaths: ['/d'],
      build: SwiftPmBuildResult(
        libraryPath: '/d/libAppPackageDependencies.dylib',
        dylibPaths: [],
        modulesDir: '/d/Modules',
        moduleMapFiles: maps,
        headerSearchPaths: ['/c/a/Public', '/c/b/Core Headers'],
      ),
    );
    expect(link.swiftcArguments, [
      '-I',
      '/d/Modules',
      '-Xcc',
      '-DSWIFT_PACKAGE',
      '-Xcc',
      '-I/c/a/Public',
      '-Xcc',
      '-I/c/b/Core Headers',
      '-Xcc',
      '-fmodule-map-file=/c/a/module.modulemap',
      '-Xcc',
      '-fmodule-map-file=/c/b/module.modulemap',
      '-F',
      '/d',
      '-Xlinker',
      '/d/libAppPackageDependencies.dylib',
    ]);
  });

  test('CocoaPods module maps alone do not enable SWIFT_PACKAGE', () {
    final link = HostPackageLink.withPods(
      swiftPm: null,
      pods: const PodProducts(
        libraries: [],
        modulesDir: '/pods/modules',
        moduleMaps: ['/pods/module.modulemap'],
        headerPaths: ['/pods/Headers'],
      ),
      assets: (bundles: const [], resources: const []),
      deploymentTarget: '15.0',
    );
    expect(link.swiftcArguments, isNot(contains('-DSWIFT_PACKAGE')));
    expect(link.swiftcArguments, contains('-I/pods/Headers'));
  });

  test('parseSwiftPmClangImports reads unique maps from debug.yaml', () {
    const yaml = '''
  "C.RealModule-arm64-apple-ios-debug.module":
    args: ["-Xcc","-fmodule-map-file=/s/checkouts/swift-numerics/Sources/_NumericsShims/include/module.modulemap","-I"]
  "C.ComplexModule":
    args: ["-Xcc","-fmodule-map-file=/s/checkouts/swift-numerics/Sources/_NumericsShims/include/module.modulemap"]
  "C.Other":
    args: ["-Xcc","-fmodule-map-file=/s/debug/Foo.build/module.modulemap"]
''';
    expect(parseSwiftPmClangImports(yaml).moduleMapFiles, [
      '/s/checkouts/swift-numerics/Sources/_NumericsShims/include/module.modulemap',
      '/s/debug/Foo.build/module.modulemap',
    ]);
  });

  test('Swift Build imports product modules and generated Clang maps', () {
    const products = 'out/Products/Debug-iphoneos';
    write('$products/Core.swiftmodule/arm64-apple-ios.swiftmodule', '');
    write('$products/Modules/Stale.swiftmodule', '');
    final map = write(
      'out/Intermediates.noindex/GeneratedModuleMaps-iphoneos/CMod.modulemap',
      'module CMod {}',
    );
    final dir = p.join(tmp.path, products);
    expect(
      swiftPmBuiltModules(
        files: files,
        debugDirectory: dir,
        modulesDirectory: dir,
        moduleMapFiles: [map.path],
      ),
      {'Core', 'CMod'},
    );
  });

  test('swiftPmBuiltModules: swiftmodules, binary frameworks and the '
      'top-level modules of the maps SwiftPM used', () {
    final debug = p.join(tmp.path, 'debug');
    Directory(
      p.join(debug, 'Modules', 'Numerics.swiftmodule'),
    ).createSync(recursive: true);
    Directory(
      p.join(debug, 'Modules', 'RealModule.swiftmodule'),
    ).createSync(recursive: true);
    write('debug/Modules/RealModule.swiftdoc', '');
    Directory(p.join(debug, 'Tiny.framework')).createSync(recursive: true);
    final map = write(
      'checkouts/x/include/module.modulemap',
      'module _NumericsShims {\n  header "a.h"\n  module Sub { }\n}\n',
    );
    // Not passed to swiftc, so not importable: never scanned.
    write('checkouts/y/module.modulemap', 'module CppBenchmarks {}\n');
    expect(
      swiftPmBuiltModules(
        files: files,
        debugDirectory: debug,
        modulesDirectory: p.join(debug, 'Modules'),
        moduleMapFiles: [map.path],
      ),
      {'Numerics', 'RealModule', 'Tiny', '_NumericsShims'},
    );
  });

  test('declaredPackageModules: products, local package targets and '
      'targets of every resolved checkout', () {
    write('LocalPkg/Package.swift', '''
let package = Package(
  name: "LocalPkg",
  products: [.library(name: "LocalPkg", targets: ["LocalPkg"])],
  targets: [
    .target(name: "LocalPkg", dependencies: ["LocalCore"]),
    .target(name: "LocalCore"),
    .testTarget(name: "LocalPkgTests"),
  ]
)
''');
    write('scratch/checkouts/swift-numerics/Package.swift', '''
targets: [.target(name: "RealModule"), .binaryTarget(name: "Bin", path: "x")]
''');
    final local = LocalSwiftPackage(p.join(tmp.path, 'LocalPkg'));
    const remote = RemoteSwiftPackage(
      url: 'https://github.com/apple/swift-numerics',
      requirement: UpToNextMajorRequirement('1.0.0'),
    );
    final declared = HostSwiftPackages(
      packages: [local, remote],
      products: [
        SwiftPackageProductDependency(productName: 'LocalPkg', package: local),
        const SwiftPackageProductDependency(
          productName: 'Numerics',
          package: remote,
        ),
      ],
      packageResolvedPath: null,
      xcodeprojPath: null,
    );
    expect(declaredPackageModules(declared, files).modules, {
      'LocalPkg',
      'LocalCore',
      'Numerics',
    });
    expect(declaredPackageModules(declared, files).complete, isFalse);
    // An earlier build resolved the graph: every target of every resolved
    // package, transitive ones included, is known.
    write('scratch/workspace-state.json', '''
{"object": {"dependencies": [
  {"packageRef": {"identity": "swift-numerics", "kind": "remoteSourceControl",
   "location": "https://github.com/apple/swift-numerics", "name": "N"},
   "subpath": "swift-numerics"},
  {"packageRef": {"identity": "swift-transitive", "kind": "remoteSourceControl",
   "location": "https://example.com/swift-transitive", "name": "T"},
   "subpath": "swift-transitive"}
]}, "version": 7}
''');
    write('scratch/checkouts/swift-transitive/Package.swift', '''
targets: [.target(name: "TransitiveCore")]
''');
    final resolved = declaredPackageModules(
      declared,
      files,
      scratchDir: p.join(tmp.path, 'scratch'),
    );
    expect(resolved.modules, {
      'LocalPkg',
      'LocalCore',
      'Numerics',
      'RealModule',
      'Bin',
      'TransitiveCore',
    });
    expect(resolved.complete, isTrue);
  });

  test('declaredPackageModules: unknown until the resolved checkouts cover '
      'every declared package', () {
    final scratch = p.join(tmp.path, 'scratch');
    const remote = RemoteSwiftPackage(
      url: 'https://github.com/firebase/firebase-ios-sdk.git',
      requirement: UpToNextMajorRequirement('11.0.0'),
    );
    const declared = HostSwiftPackages(
      packages: [remote],
      products: [
        SwiftPackageProductDependency(
          productName: 'FirebaseAnalytics',
          package: remote,
        ),
      ],
      packageResolvedPath: null,
      xcodeprojPath: null,
    );
    // No workspace yet.
    expect(
      declaredPackageModules(declared, files, scratchDir: scratch).complete,
      isFalse,
    );
    // A workspace resolved for other packages.
    write('scratch/workspace-state.json', '''
{"object": {"dependencies": [
  {"packageRef": {"identity": "alamofire", "kind": "remoteSourceControl",
   "location": "https://github.com/Alamofire/Alamofire", "name": "A"},
   "subpath": "Alamofire"}
]}}
''');
    write('scratch/checkouts/Alamofire/Package.swift', '.target(name: "A")');
    expect(
      declaredPackageModules(declared, files, scratchDir: scratch).complete,
      isFalse,
    );
    // Resolved, but a checkout is missing on disk.
    write('scratch/workspace-state.json', '''
{"object": {"dependencies": [
  {"packageRef": {"identity": "firebase-ios-sdk", "kind": "remoteSourceControl",
   "location": "https://github.com/firebase/firebase-ios-sdk", "name": "F"},
   "subpath": "firebase-ios-sdk"},
  {"packageRef": {"identity": "googleutilities", "kind": "remoteSourceControl",
   "location": "https://github.com/google/GoogleUtilities", "name": "G"},
   "subpath": "GoogleUtilities"}
]}}
''');
    write(
      'scratch/checkouts/firebase-ios-sdk/Package.swift',
      '.target(name: "FirebaseCore")',
    );
    final partial = declaredPackageModules(
      declared,
      files,
      scratchDir: scratch,
    );
    expect(partial.complete, isFalse);
    expect(partial.modules, contains('FirebaseCore'));
    write(
      'scratch/checkouts/GoogleUtilities/Package.swift',
      '.target(name: "GU")',
    );
    expect(
      declaredPackageModules(declared, files, scratchDir: scratch).complete,
      isTrue,
    );
  });

  test('declaredPackageModules: a local package with a remote dependency '
      'is unknown until resolved, a path-only one is known', () {
    write('Local/Package.swift', '''
dependencies: [.package(path: "../Inner")],
targets: [.target(name: "Local")]
''');
    write('Inner/Package.swift', '.target(name: "InnerCore")');
    final local = LocalSwiftPackage(p.join(tmp.path, 'Local'));
    HostSwiftPackages decl(LocalSwiftPackage l) => HostSwiftPackages(
      packages: [l],
      products: [
        SwiftPackageProductDependency(productName: 'Local', package: l),
      ],
      packageResolvedPath: null,
      xcodeprojPath: null,
    );
    final known = declaredPackageModules(decl(local), files);
    expect(known.complete, isTrue);
    expect(known.modules, {'Local', 'InnerCore'});
    write('Inner/Package.swift', '''
dependencies: [.package(url: "https://github.com/apple/swift-numerics", from: "1.0.0")],
targets: [.target(name: "InnerCore")]
''');
    expect(declaredPackageModules(decl(local), files).complete, isFalse);
  });
}
