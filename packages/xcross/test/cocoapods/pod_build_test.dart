// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/cocoapods/pod_build.dart';
import 'package:xcross/src/shared/cocoapods/pod_products.dart';
import 'package:xcross/src/shared/errors/errors.dart';

import '../swift_app/builder/support/swift_builder_fixtures.dart';

void main() {
  late SwiftBuilderFixtureHarness h;
  setUp(() {
    h = SwiftBuilderFixtureHarness.create();
  });
  tearDown(() => h.dispose());
  void write(String path, String content) {
    final file = File(h.paths.join(h.rootDir.path, 'Pods', path));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
  }

  void setupProject({
    String other = 'Pods-Other',
    String basePhases = 'CS',
    String shim = 'Shim.m',
    String extraSettings = '',
  }) {
    write('Pods.xcodeproj/project.pbxproj', '''
 { rootObject = P; objects = {
 P = {isa = PBXProject; targets = (A,B,C,D,F);};
 A = {isa = PBXNativeTarget; name = Pods-App; dependencies = (DB,DC,DF); buildConfigurationList = AL;};
 B = {isa = PBXNativeTarget; name = Mixed; dependencies = (DC); buildPhases = (BS,BH); buildConfigurationList = BL;};
 C = {isa = PBXNativeTarget; name = Base; buildPhases = ($basePhases);};
 D = {isa = PBXAggregateTarget; name = $other;};
 F = {isa = PBXNativeTarget; name = Flutter; buildPhases = (CS);};
 DB = {isa = PBXTargetDependency; target = B;};
 DC = {isa = PBXTargetDependency; target = C;};
 DF = {isa = PBXTargetDependency; target = F;};
 BS = {isa = PBXSourcesBuildPhase; files = (S,O);};
 BH = {isa = PBXHeadersBuildPhase; files = (H);};
 CS = {isa = PBXSourcesBuildPhase; files = (M);};
 CH = {isa = PBXHeadersBuildPhase; files = (G);};
 G = {isa = PBXBuildFile; fileRef = GF; settings = {ATTRIBUTES = (Public);};};
 GF = {isa = PBXFileReference; path = Base.h; sourceTree = SOURCE_ROOT;};
 S = {isa = PBXBuildFile; fileRef = SF;}; O = {isa = PBXBuildFile; fileRef = OF;};
 M = {isa = PBXBuildFile; fileRef = MF;}; H = {isa = PBXBuildFile; fileRef = HF; settings = {ATTRIBUTES = (Public);};};
 SF = {isa = PBXFileReference; path = Plugin.swift; sourceTree = SOURCE_ROOT;};
 OF = {isa = PBXFileReference; path = $shim; sourceTree = SOURCE_ROOT;};
 MF = {isa = PBXFileReference; path = Base.c; sourceTree = SOURCE_ROOT;};
 HF = {isa = PBXFileReference; path = Shim.h; sourceTree = SOURCE_ROOT;};
 X = {isa = PBXFileReference; path = Pod.xcconfig; sourceTree = SOURCE_ROOT;};
 AX = {isa = PBXFileReference; path = Aggregate.xcconfig; sourceTree = SOURCE_ROOT;};
 AL = {isa = XCConfigurationList; buildConfigurations = (AC);};
 AC = {isa = XCBuildConfiguration; name = Debug; baseConfigurationReference = AX; buildSettings = {OTHER_LDFLAGS = "";};};
 BL = {isa = XCConfigurationList; buildConfigurations = (BC);};
 BC = {isa = XCBuildConfiguration; name = Debug; baseConfigurationReference = X; buildSettings = {GCC_PREFIX_HEADER = "Support Files/prefix.pch";};};
 }; }
 ''');
    write(
      'Pod.xcconfig',
      'PRODUCT_MODULE_NAME = Plugin\nGCC_PREPROCESSOR_DEFINITIONS = CUSTOM=1\nMODULEMAP_FILE = Plugin.modulemap\nSWIFT_VERSION = 5.5\nBUILD_LIBRARY_FOR_DISTRIBUTION = YES\n$extraSettings',
    );
    write(
      'Plugin.modulemap',
      'framework module Plugin { umbrella header "Plugin-umbrella.h" export * }',
    );
    write(
      'Aggregate.xcconfig',
      'OTHER_LDFLAGS = -framework Plugin -lBase -framework UIKit',
    );
    write('Shim.h', '');
    write('Plugin-umbrella.h', '#import "Shim.h"');
  }

  Future<PodProducts> build(String app, {String enginePod = 'Flutter'}) =>
      buildPods(
        enginePod: enginePod,
        platform: h.iphoneTarget(),
        runner: h.runner,
        compiler: NativeTargetCompiler(
          runner: h.runner,
          toolchain: h.resolveSyncFixtureToolchain(h.iphoneTarget()),
        ),
        directory: h.rootDir.path,
        appTarget: app,
        configuration: 'Debug',
        minimumOs: '15.0',
        output: h.paths.join(h.rootDir.path, 'output'),
        frameworkSearchPaths: ['FlutterSDK'],
      );
  test(
    'links a vendored binding object and transitive pod, not the engine stub',
    () async {
      setupProject();
      final project = File(
        h.paths.join(
          h.rootDir.path,
          'Pods',
          'Pods.xcodeproj',
          'project.pbxproj',
        ),
      );
      write(
        'Pods.xcodeproj/project.pbxproj',
        project
            .readAsStringSync()
            .replaceFirst('name = Flutter;', 'name = EngineStub;')
            .replaceFirst('name = Base;', 'name = FlexLayout;')
            .replaceFirst('path = Base.c;', 'path = Yoga.cpp;')
            .replaceFirst(
              'fileRef = MF;',
              'fileRef = MF; settings = {COMPILER_FLAGS = "-Wall -std=c++20 -fPIC";};',
            )
            .replaceFirst('name = Mixed;', 'name = vendor_ios;')
            .replaceFirst('buildPhases = (BS,BH);', 'buildPhases = ();'),
      );
      write(
        'Aggregate.xcconfig',
        'OTHER_LDFLAGS = -framework EngineStub -framework FlexLayout -framework vendor_ios -lc++',
      );
      write(
        'Target Support Files/vendor_ios/vendor_ios-xcframeworks.sh',
        r'install_xcframework "${PODS_ROOT}/../.symlinks/plugins/vendor_ios/ios/vendor_ios.xcframework" "vendor_ios" "framework" "ios-arm64"',
      );
      const root = '../.symlinks/plugins/vendor_ios/ios/vendor_ios.xcframework';
      write('$root/Info.plist', '''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>AvailableLibraries</key><array><dict>
<key>LibraryIdentifier</key><string>ios-arm64</string>
<key>LibraryPath</key><string>vendor_ios.framework</string>
<key>SupportedPlatform</key><string>ios</string>
<key>SupportedArchitectures</key><array><string>arm64</string></array>
</dict></array></dict></plist>''');
      final object = ByteData(32)
        ..setUint32(0, 0xfeedfacf, Endian.little)
        ..setUint32(12, 1, Endian.little);
      File(
          h.paths.join(
            h.rootDir.path,
            'Pods',
            root,
            'ios-arm64',
            'vendor_ios.framework',
            'vendor_ios',
          ),
        )
        ..createSync(recursive: true)
        ..writeAsBytesSync(object.buffer.asUint8List());
      final products = await build('App', enginePod: 'EngineStub');
      expect(
        h.processHandler.invocations.first.arguments,
        contains('-std=c++20'),
      );
      expect(
        h.processHandler.invocations.first.arguments,
        isNot(contains('-fno-cxx-modules')),
      );
      expect(products.libraries.single, endsWith('libFlexLayout.a'));
      expect(products.linkFlags, ['-framework', 'vendor_ios', '-lc++']);
      expect(products.frameworkPaths, contains(endsWith('ios-arm64')));
      expect(products.embedFrameworks, isEmpty);
    },
  );
  test(
    'selects vendored inputs before compiling and preserves weak links',
    () async {
      setupProject();
      write(
        'Target Support Files/Base/Base-xcframeworks.sh',
        r'install_xcframework "${PODS_ROOT}/Kit.xcframework" "Kit" "framework"',
      );
      write('Aggregate.xcconfig', 'OTHER_LDFLAGS = -weak_framework Kit');
      write('Kit.xcframework/Info.plist', '''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>AvailableLibraries</key><array><dict>
<key>LibraryIdentifier</key><string>device</string>
<key>LibraryPath</key><string>Kit.framework</string>
<key>SupportedPlatform</key><string>ios</string>
<key>SupportedArchitectures</key><array><string>arm64</string></array>
</dict></array></dict></plist>''');
      final dir = h.paths.join(
        h.rootDir.path,
        'Pods',
        'Kit.xcframework',
        'device',
      );
      final framework = h.paths.join(dir, 'Kit.framework');
      write(
        'Kit.xcframework/device/Kit.framework/Modules/module.modulemap',
        'framework module Kit {}',
      );
      final bytes = ByteData(32)
        ..setUint32(0, 0xfeedfacf, Endian.little)
        ..setUint32(12, 6, Endian.little);
      File(
        h.paths.join(framework, 'Kit'),
      ).writeAsBytesSync(bytes.buffer.asUint8List());
      final products = await build('App');
      expect(products.embedFrameworks, [framework]);
      expect(products.modules.values, contains('Kit'));
      expect(products.linkFlags, ['-weak_framework', 'Kit']);
      expect(products.frameworkPaths, contains(dir));
      expect(h.processHandler.invocations[2].arguments, contains(dir));
    },
  );
  test(
    'compiles shared dependency once, then Swift and its classic shim',
    () async {
      setupProject();
      final products = await build('App');
      expect(products.modules, {'Base': 'Base', 'Mixed': 'Plugin'});
      expect(products.linkFlags, ['-framework', 'UIKit']);
      final calls = h.processHandler.invocations;
      expect(calls.map((i) => h.paths.basenameWithoutExtension(i.executable)), [
        'clang',
        'llvm-ar',
        'swiftc',
        'clang',
        'llvm-ar',
      ]);
      expect(
        calls[2].arguments,
        containsAll([
          '-import-underlying-module',
          '-enable-library-evolution',
          'COCOAPODS',
          'FlutterSDK',
          h.paths.join(products.modulesDir, 'Plugin.swiftmodule'),
        ]),
      );
      expect(calls[2].arguments, containsAllInOrder(['-swift-version', '5']));
      expect(calls[2].arguments, isNot(contains('-fno-cxx-modules')));
      expect(calls[3].arguments, isNot(contains('-fno-cxx-modules')));
      expect(
        calls[3].arguments,
        containsAll([
          '-DCOCOAPODS=1',
          '-DCUSTOM=1',
          '-fmodule-name=Plugin',
          '-include',
          h.paths.join(h.rootDir.path, 'Pods', 'Support Files', 'prefix.pch'),
        ]),
      );
      expect(products.moduleMaps.single, endsWith('module.modulemap'));
      expect(
        File(products.moduleMaps.single).readAsStringSync(),
        startsWith('module Plugin'),
      );
      expect(
        products.headerPaths,
        contains(h.paths.join(products.headerPaths.first, 'Plugin')),
      );
      expect(
        File(
          h.paths.join(
            products.headerPaths.first,
            'Plugin',
            'Plugin-umbrella.h',
          ),
        ).readAsStringSync(),
        '#import "Shim.h"',
      );
      expect(
        File(
          h.paths.join(products.headerPaths.first, 'Plugin', 'Plugin-Swift.h'),
        ).readAsStringSync(),
        contains('generated-headers/Plugin-Swift.h'),
      );
    },
  );
  for (final extension in ['cpp', 'mm']) {
    test(
      'distribution pod keeps its own .$extension headers textual',
      () async {
        setupProject(shim: 'Shim.$extension');
        final products = await build('App');
        final calls = h.processHandler.invocations;
        expect(calls[2].arguments, contains('-import-underlying-module'));
        expect(calls[2].arguments, isNot(contains('-fno-cxx-modules')));
        expect(
          calls[3].arguments,
          containsAllInOrder([
            '-fmodules',
            '-fmodule-map-file=${products.moduleMaps.single}',
            '-fmodule-name=Plugin',
            '-fno-cxx-modules',
          ]),
        );
      },
    );
  }
  for (final setting in ['OTHER_CFLAGS', 'OTHER_CPLUSPLUSFLAGS']) {
    test('honors explicit C++ modules in $setting', () async {
      setupProject(
        shim: 'Shim.mm',
        extraSettings: '$setting = -fcxx-modules\n',
      );
      await build('App');
      final args = h.processHandler.invocations[3].arguments;
      expect(args, contains('-fcxx-modules'));
      expect(args, isNot(contains('-fno-cxx-modules')));
    });
  }
  test("searches a pod's own headers before another pod's", () async {
    setupProject(basePhases: 'CS,CH');
    write('Base.h', '');
    final products = await build('App');
    final include = products.headerPaths.first;
    expect(
      h.processHandler.invocations[3].arguments,
      containsAllInOrder([
        h.paths.join(include, 'Plugin'),
        h.paths.join(h.rootDir.path, 'Pods'),
        h.paths.join(include, 'Base'),
      ]),
    );
  });
  test('resolves named archives in order and retains SDK libraries', () async {
    setupProject();
    write('Aggregate.xcconfig', r'''
LIBRARY_SEARCH_PATHS = $(inherited) "${PODS_ROOT}/Vendor Kit" Backup
OTHER_LDFLAGS = -l"Vendor" -lVendor -lBase -lz -lc++
''');
    write('Vendor Kit/libVendor.a', '!<arch>\n');
    write('Vendor Kit/libUnused.a', '!<arch>\n');
    write('Backup/libVendor.a', '!<arch>\n');
    final products = await build('App');
    expect(products.libraries.skip(2), [
      h.paths.join(h.rootDir.path, 'Pods', 'Vendor Kit', 'libVendor.a'),
    ]);
    expect(products.linkFlags, ['-lz', '-lc++']);
  });
  test('rejects ambiguous aggregate', () async {
    setupProject();
    await expectLater(build('Missing'), throwsA(isA<XcrossError>()));
  });
  test('uses the single aggregate when app target differs', () async {
    setupProject(other: 'Resources');
    final products = await build('Renamed');
    expect(products.modules.keys, ['Base', 'Mixed']);
  });
}
