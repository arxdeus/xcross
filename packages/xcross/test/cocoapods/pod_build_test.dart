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
    write('Pod.xcconfig', '''
PRODUCT_MODULE_NAME = Plugin
GCC_PREPROCESSOR_DEFINITIONS = CUSTOM=1
MODULEMAP_FILE = Plugin.modulemap
SWIFT_VERSION = 5.5
BUILD_LIBRARY_FOR_DISTRIBUTION = YES
$extraSettings
''');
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
      final yogaArgs = h.processHandler.invocations.first.arguments;
      expect(yogaArgs, contains('-std=c++20'));
      expect(yogaArgs, contains('-fno-cxx-modules'));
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
      final swiftArgs = calls[2].arguments;
      final shimArgs = calls[3].arguments;
      expect(
        swiftArgs,
        containsAll([
          '-import-underlying-module',
          '-enable-library-evolution',
          'COCOAPODS',
          'FlutterSDK',
          h.paths.join(products.modulesDir, 'Plugin.swiftmodule'),
        ]),
      );
      expect(swiftArgs, containsAllInOrder(['-swift-version', '5']));
      expect(swiftArgs, isNot(contains('-fno-cxx-modules')));
      expect(shimArgs, isNot(contains('-fno-cxx-modules')));
      expect(
        shimArgs,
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
        allOf(
          startsWith('module Plugin'),
          contains('module Plugin.Swift {\n  header "Plugin-Swift.h"'),
        ),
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
  for (final shim in ['Shim.cpp', 'Shim.mm']) {
    test('distribution pod keeps headers textual for $shim', () async {
      setupProject(shim: shim);
      final products = await build('App');
      final swiftArgs = h.processHandler.invocations[2].arguments;
      final shimArgs = h.processHandler.invocations[3].arguments;
      expect(swiftArgs, contains('-import-underlying-module'));
      expect(swiftArgs, isNot(contains('-fno-cxx-modules')));
      expect(
        shimArgs,
        containsAllInOrder([
          '-fmodules',
          '-fmodule-name=Plugin',
          '-fno-cxx-modules',
        ]),
      );
      expect(
        shimArgs,
        isNot(contains('-fmodule-map-file=${products.moduleMaps.single}')),
      );
    });
  }
  for (final setting in ['OTHER_CFLAGS', 'OTHER_CPLUSPLUSFLAGS']) {
    test('honors explicit C++ modules in $setting', () async {
      setupProject(shim: 'Shim.mm', extraSettings: '$setting = -fcxx-modules');
      await build('App');
      final shimArgs = h.processHandler.invocations[3].arguments;
      expect(shimArgs, contains('-fcxx-modules'));
      expect(shimArgs, isNot(contains('-fno-cxx-modules')));
    });
  }
  for (final (shim, flags) in [
    ('Shim.m', ['-DNO_ASM', '-w', '-fno-objc-arc']),
    ('Shim.mm', ['-DNO_ASM', '-w', '-std=c++20', '-fno-objc-arc']),
  ]) {
    test('applies podspec compiler flags to $shim', () async {
      setupProject(shim: shim);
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
        project.readAsStringSync().replaceFirst(
          'fileRef = OF;',
          'fileRef = OF; settings = {COMPILER_FLAGS = "-DNO_ASM -w -std=c++20 -fno-objc-arc";};',
        ),
      );
      await build('App');
      final args = h.processHandler.invocations[3].arguments;
      expect(args, containsAllInOrder(['-fobjc-arc', ...flags]));
      expect(args.contains('-std=c++20'), flags.contains('-std=c++20'));
      expect(
        h.processHandler.invocations[0].arguments,
        isNot(contains('-DNO_ASM')),
      );
    });
  }
  test('keeps C++ textual without library evolution', () async {
    setupProject(
      shim: 'Shim.mm',
      extraSettings: 'BUILD_LIBRARY_FOR_DISTRIBUTION = NO',
    );
    await build('App');
    expect(
      h.processHandler.invocations[3].arguments,
      contains('-fno-cxx-modules'),
    );
  });
  test('stages nested public headers at their copy destination', () async {
    setupProject();
    final project = File(
      h.paths.join(h.rootDir.path, 'Pods', 'Pods.xcodeproj', 'project.pbxproj'),
    );
    write(
      'Pods.xcodeproj/project.pbxproj',
      project
          .readAsStringSync()
          .replaceFirst(
            'buildPhases = (BS,BH);',
            'buildPhases = (BS,BH,NP,NV,RP);',
          )
          .replaceFirst(' S = {isa = PBXBuildFile;', r'''
 NP = {isa = PBXCopyFilesBuildPhase; dstPath = "$(PUBLIC_HEADERS_FOLDER_PATH)/crypto/aes"; dstSubfolderSpec = 16; files = (N);};
 NV = {isa = PBXCopyFilesBuildPhase; dstPath = "$(PRIVATE_HEADERS_FOLDER_PATH)/crypto"; dstSubfolderSpec = 16; files = (V);};
 RP = {isa = PBXCopyFilesBuildPhase; dstPath = "$(PUBLIC_HEADERS_FOLDER_PATH)/."; dstSubfolderSpec = 16; files = (R);};
 N = {isa = PBXBuildFile; fileRef = NF;};
 V = {isa = PBXBuildFile; fileRef = VF;};
 R = {isa = PBXBuildFile; fileRef = RF;};
 NF = {isa = PBXFileReference; path = src/crypto/aes/aes.c.inc; sourceTree = SOURCE_ROOT;};
 VF = {isa = PBXFileReference; path = src/crypto/internal.h; sourceTree = SOURCE_ROOT;};
 RF = {isa = PBXFileReference; path = include/Shim.h; sourceTree = SOURCE_ROOT;};
 S = {isa = PBXBuildFile;'''),
    );
    final products = await build('App');
    final module = h.paths.join(products.headerPaths.first, 'Plugin');
    expect(
      File(
        h.paths.join(module, 'crypto', 'aes', 'aes.c.inc'),
      ).readAsStringSync(),
      endsWith('/Pods/src/crypto/aes/aes.c.inc"\n'),
    );
    expect(
      File(h.paths.join(module, 'crypto', 'internal.h')).existsSync(),
      isFalse,
    );
    expect(
      File(h.paths.join(module, 'Shim.h')).readAsStringSync(),
      endsWith('/Pods/include/Shim.h"\n'),
    );
  });
  test(
    'a folder shadowing an SDK header resolves quoted includes only',
    () async {
      // On Windows leveldb's block.h answers the SDK's <Block.h>.
      setupProject(basePhases: 'CS,CH');
      final sdk = h.resolveSyncFixtureToolchain(h.iphoneTarget()).sdkPath;
      File(h.paths.join(sdk, 'usr', 'include', 'Base.h'))
        ..createSync(recursive: true)
        ..writeAsStringSync('');
      write('base.h', '');
      final products = await build('App');
      final module = h.paths.join(products.headerPaths.first, 'Base');
      final pods = h.paths.join(h.rootDir.path, 'Pods');
      final args = h.processHandler.invocations.first.arguments;
      for (final dir in [module, pods]) {
        expect(args, containsAllInOrder(['-iquote', dir]));
        expect(args.indexOf(dir), args.lastIndexOf(dir));
      }
      expect(products.headerPaths, isNot(contains(module)));
    },
  );
  test('passes escaped string macros with their quotes', () async {
    setupProject(
      extraSettings: r'''
GCC_PREPROCESSOR_DEFINITIONS = $(inherited) LIBRARY_VERSION=\"17.2.0\" LIBRARY_NAME=\"flutter-fire-fcm\"
''',
    );
    await build('App');
    for (final call in h.processHandler.invocations.skip(2).take(2)) {
      expect(
        call.arguments,
        containsAll([
          '-DLIBRARY_VERSION="17.2.0"',
          '-DLIBRARY_NAME="flutter-fire-fcm"',
        ]),
      );
    }
  });
  test('pod flags override the relaxed pointer conversion error', () async {
    setupProject(
      extraSettings: 'OTHER_CFLAGS = -Werror=incompatible-pointer-types',
    );
    await build('App');
    expect(
      h.processHandler.invocations[3].arguments,
      containsAllInOrder([
        '-Wno-error=incompatible-pointer-types',
        '-Werror=incompatible-pointer-types',
      ]),
    );
  });
  test('merges submodules inferred for forwarding headers', () async {
    setupProject();
    write('Plugin.modulemap', '''
framework module Plugin {
  umbrella header "Plugin-umbrella.h"
  export *
  module * { export * }
}
''');
    var products = await build('App');
    String map() => File(products.moduleMaps.single).readAsStringSync();
    expect(map(), isNot(contains('module *')));
    expect(map(), isNot(contains('textual')));
    expect(map(), contains('module Plugin.Swift {'));
    write('Plugin-umbrella.h', '');
    products = await build('App');
    expect(map(), contains('textual header "Shim.h"'));
  });
  test('forwards Objective-C headers with #import', () async {
    // One header is reached by its real path and through the forwarder, and
    // has no include guard. A second #include would redefine its classes.
    setupProject(basePhases: 'CS,CH');
    write('Base.h', '#include <stdint.h>\n');
    write('Shim.h', '#import <Foundation/Foundation.h>\n@interface Shim\n@end');
    final products = await build('App');
    String header(String module, String name) => File(
      h.paths.join(products.headerPaths.first, module, name),
    ).readAsStringSync();
    expect(header('Plugin', 'Shim.h'), startsWith('#import "'));
    expect(header('Base', 'Base.h'), startsWith('#include "'));
  });
  test('USE_HEADERMAP=NO searches only declared header paths', () async {
    // BoringSSL's time.h would otherwise shadow the SDK's <time.h>.
    setupProject(
      extraSettings: r'''
USE_HEADERMAP = NO
USER_HEADER_SEARCH_PATHS = "$(PODS_ROOT)/Plugin/src"
''',
    );
    final products = await build('App');
    final module = h.paths.join(products.headerPaths.first, 'Plugin');
    final pods = h.paths.join(h.rootDir.path, 'Pods');
    final args = h.processHandler.invocations[3].arguments;
    expect(args, isNot(contains(module)));
    expect(args, isNot(contains(pods)));
    expect(
      args,
      containsAllInOrder(['-iquote', h.paths.join(pods, 'Plugin', 'src')]),
    );
    expect(products.headerPaths, isNot(contains(module)));
  });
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
