// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/apple/mach_o_code_signature.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/artifact/embedded_extension.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_assembler.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_resources.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_info_plist.dart';
import 'package:xcross/src/shared/swift_app/builder/xcframework_resolver.dart';
import 'package:xcross/src/shared/swift_app/builder/xcode_build_settings.dart';
import 'package:xcross/src/shared/swift_app/builder/xcode_project_builder.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

import 'support/swift_builder_fixtures.dart';

void main() {
  late SwiftBuilderFixtureHarness harness;

  setUp(() {
    harness = SwiftBuilderFixtureHarness.create();
  });

  tearDown(() => harness.dispose());

  XcodeProjectBuilder createBuilder(SwiftAppTarget target) {
    final fs = harness.host.fileSystem;
    final paths = harness.paths;
    final toolchain = harness.resolveSyncFixtureToolchain(target);
    final resources = SwiftBundleResources(
      fileSystem: fs,
      paths: paths,
      log: harness.log,
    );
    return XcodeProjectBuilder(
      runner: harness.runner,
      target: target,
      toolchain: toolchain,
      swiftPmBuilder: harness.createSwiftPmBuilder(
        target,
        hostPolicy: const FixtureModuleWarmupPolicy(),
      ),
      compiler: NativeTargetCompiler(
        runner: harness.runner,
        toolchain: toolchain,
      ),
      resources: resources,
      infoPlist: SwiftInfoPlist(
        fileSystem: fs,
        paths: paths,
        target: target,
        log: harness.log,
      ),
      assembler: SwiftBundleAssembler(
        target: target,
        resources: resources,
        log: harness.log,
      ),
    );
  }

  test(
    'builds standalone .xcodeproj without config file: multi-target topological deps, xcconfig [sdk=], synchronized folder, xcframework, appex, and simulator AdHocSigner',
    () async {
      final ctx = harness.paths;
      final root = ctx.join(harness.rootDir.path, 'NativeApp');
      final xcodeproj = ctx.join(root, 'NativeApp.xcodeproj');
      Directory(xcodeproj).createSync(recursive: true);

      // Source files: CoreStatic (C), MyKit (synchronized mixed Swift+ObjC),
      // MyExt (appExtension), NativeApp (application).
      final coreC = ctx.join(root, 'CoreStatic', 'core.c');
      File(coreC)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('int core_val(void) { return 42; }\n');

      final kitDir = ctx.join(root, 'MyKit');
      Directory(ctx.join(kitDir, 'Sub')).createSync(recursive: true);
      File(
        ctx.join(kitDir, 'Kit.swift'),
      ).writeAsStringSync('public struct Kit {}\n');
      File(
        ctx.join(kitDir, 'Sub', 'Bridge.m'),
      ).writeAsStringSync('#import "MyKit.h"\n');
      File(
        ctx.join(kitDir, 'MyKit.h'),
      ).writeAsStringSync('int kit_fn(void);\n');
      File(ctx.join(kitDir, 'Vendor', 'Inc', 'v.h'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('#define V 1\n');

      final extSwift = ctx.join(root, 'MyExt', 'Ext.swift');
      File(extSwift)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('struct ExtEntry {}\n');
      final extPlist = ctx.join(root, 'MyExt', 'Info.plist');
      File(extPlist).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>NSExtension</key>
  <dict><key>NSExtensionPointIdentifier</key><string>com.apple.share-services</string></dict>
</dict></plist>
''');

      final appSwift = ctx.join(root, 'App', 'main.swift');
      File(appSwift)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('import MyKit\n');

      // Config with [sdk=iphonesimulator*] conditional flags.
      final xcconfig = ctx.join(root, 'Config.xcconfig');
      File(xcconfig).writeAsStringSync(r'''
HEADER_SEARCH_PATHS = $(inherited) "MyKit/Vendor/**"
OTHER_SWIFT_FLAGS[sdk=iphonesimulator*] = $(inherited) -D SIM_ONLY
''');

      // Prebuilt .xcframework with both device & simulator slices.
      final xcfw = ctx.join(root, 'Vendors', 'Analytics.xcframework');
      final simFw = ctx.join(
        xcfw,
        'ios-arm64_x86_64-simulator',
        'Analytics.framework',
      );
      final devFw = ctx.join(xcfw, 'ios-arm64', 'Analytics.framework');
      Directory(ctx.join(simFw, 'Headers')).createSync(recursive: true);
      Directory(ctx.join(devFw, 'Headers')).createSync(recursive: true);
      File(ctx.join(simFw, 'Analytics')).writeAsBytesSync(linkableMachODylib());
      File(ctx.join(devFw, 'Analytics')).writeAsBytesSync(linkableMachODylib());
      final xcfwPlist = PropertyListSerialization.dataWithPropertyList({
        'AvailableLibraries': [
          {
            'LibraryIdentifier': 'ios-arm64',
            'LibraryPath': 'Analytics.framework',
            'BinaryPath': 'Analytics.framework/Analytics',
            'HeadersPath': 'Analytics.framework/Headers',
            'SupportedArchitectures': ['arm64'],
            'SupportedPlatform': 'ios',
          },
          {
            'LibraryIdentifier': 'ios-arm64_x86_64-simulator',
            'LibraryPath': 'Analytics.framework',
            'BinaryPath': 'Analytics.framework/Analytics',
            'HeadersPath': 'Analytics.framework/Headers',
            'SupportedArchitectures': ['arm64', 'x86_64'],
            'SupportedPlatform': 'ios',
            'SupportedPlatformVariant': 'simulator',
          },
        ],
      });
      File(ctx.join(xcfw, 'Info.plist')).writeAsBytesSync(
        xcfwPlist.buffer.asUint8List(
          xcfwPlist.offsetInBytes,
          xcfwPlist.lengthInBytes,
        ),
      );

      File(ctx.join(xcodeproj, 'project.pbxproj')).writeAsStringSync(r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 77;
  rootObject = PROJ_ROOT;
  objects = {
    PROJ_ROOT = {
      isa = PBXProject;
      buildConfigurationList = PROJ_CFGS;
      developmentRegion = en;
      mainGroup = GRP_MAIN;
      targets = (TGT_APP, TGT_KIT, TGT_CORE, TGT_EXT);
    };
    GRP_MAIN = {
      isa = PBXGroup;
      children = (GRP_SYNC_KIT, REF_CORE_C, REF_KIT_H, REF_EXT_SW, REF_EXT_PL, REF_APP_SW, REF_XCCONFIG, REF_XCFW);
      sourceTree = "<group>";
    };
    GRP_SYNC_KIT = {
      isa = PBXFileSystemSynchronizedRootGroup;
      path = MyKit;
      sourceTree = "<group>";
    };
    REF_CORE_C = { isa = PBXFileReference; path = CoreStatic/core.c; sourceTree = "<group>"; };
    REF_KIT_H = { isa = PBXFileReference; path = MyKit/MyKit.h; sourceTree = "<group>"; };
    REF_EXT_SW = { isa = PBXFileReference; path = MyExt/Ext.swift; sourceTree = "<group>"; };
    REF_EXT_PL = { isa = PBXFileReference; path = MyExt/Info.plist; sourceTree = "<group>"; };
    REF_APP_SW = { isa = PBXFileReference; path = App/main.swift; sourceTree = "<group>"; };
    REF_XCCONFIG = { isa = PBXFileReference; path = Config.xcconfig; sourceTree = "<group>"; };
    REF_XCFW = { isa = PBXFileReference; path = Vendors/Analytics.xcframework; lastKnownFileType = wrapper.xcframework; sourceTree = "<group>"; };

    PROD_CORE = { isa = PBXFileReference; path = libCoreStatic.a; sourceTree = BUILT_PRODUCTS_DIR; };
    PROD_KIT = { isa = PBXFileReference; path = MyKit.framework; sourceTree = BUILT_PRODUCTS_DIR; };
    PROD_EXT = { isa = PBXFileReference; path = MyExt.appex; sourceTree = BUILT_PRODUCTS_DIR; };
    PROD_APP = { isa = PBXFileReference; path = NativeApp.app; sourceTree = BUILT_PRODUCTS_DIR; };

    BF_CORE_C = { isa = PBXBuildFile; fileRef = REF_CORE_C; };
    BF_KIT_H = { isa = PBXBuildFile; fileRef = REF_KIT_H; settings = { ATTRIBUTES = (Public, ); }; };
    BF_EXT_SW = { isa = PBXBuildFile; fileRef = REF_EXT_SW; };
    BF_APP_SW = { isa = PBXBuildFile; fileRef = REF_APP_SW; };
    BF_APP_LINK_CORE = { isa = PBXBuildFile; fileRef = PROD_CORE; };
    BF_APP_LINK_KIT = { isa = PBXBuildFile; fileRef = PROD_KIT; };
    BF_APP_LINK_XCFW = { isa = PBXBuildFile; fileRef = REF_XCFW; };
    BF_APP_COPY_EXT = { isa = PBXBuildFile; fileRef = PROD_EXT; };

    DEP_CORE = { isa = PBXTargetDependency; target = TGT_CORE; };
    DEP_KIT = { isa = PBXTargetDependency; target = TGT_KIT; };
    DEP_EXT = { isa = PBXTargetDependency; target = TGT_EXT; };

    PH_CORE_SRC = { isa = PBXSourcesBuildPhase; files = (BF_CORE_C); };
    PH_KIT_HDR = { isa = PBXHeadersBuildPhase; files = (BF_KIT_H); };
    PH_KIT_SRC = { isa = PBXSourcesBuildPhase; files = (); };
    PH_EXT_SRC = { isa = PBXSourcesBuildPhase; files = (BF_EXT_SW); };
    PH_APP_SRC = { isa = PBXSourcesBuildPhase; files = (BF_APP_SW); };
    PH_APP_FW = { isa = PBXFrameworksBuildPhase; files = (BF_APP_LINK_CORE, BF_APP_LINK_KIT, BF_APP_LINK_XCFW); };
    PH_APP_PLUGINS = { isa = PBXCopyFilesBuildPhase; dstSubfolderSpec = 13; dstPath = ""; files = (BF_APP_COPY_EXT); };
    PH_APP_SCRIPT = { isa = PBXShellScriptBuildPhase; name = "Gen Notice"; shellPath = /bin/sh; shellScript = "echo hi"; };

    TGT_CORE = {
      isa = PBXNativeTarget;
      name = CoreStatic;
      productName = CoreStatic;
      productType = "com.apple.product-type.library.static";
      productReference = PROD_CORE;
      buildConfigurationList = CORE_CFGS;
      buildPhases = (PH_CORE_SRC);
    };
    TGT_KIT = {
      isa = PBXNativeTarget;
      name = MyKit;
      productName = MyKit;
      productType = "com.apple.product-type.framework";
      productReference = PROD_KIT;
      fileSystemSynchronizedGroups = (GRP_SYNC_KIT);
      buildConfigurationList = KIT_CFGS;
      dependencies = (DEP_CORE);
      buildPhases = (PH_KIT_HDR, PH_KIT_SRC);
    };
    TGT_EXT = {
      isa = PBXNativeTarget;
      name = MyExt;
      productName = MyExt;
      productType = "com.apple.product-type.app-extension";
      productReference = PROD_EXT;
      buildConfigurationList = EXT_CFGS;
      buildPhases = (PH_EXT_SRC);
    };
    TGT_APP = {
      isa = PBXNativeTarget;
      name = NativeApp;
      productName = NativeApp;
      productType = "com.apple.product-type.application";
      productReference = PROD_APP;
      buildConfigurationList = APP_CFGS;
      dependencies = (DEP_CORE, DEP_KIT, DEP_EXT);
      buildPhases = (PH_APP_SCRIPT, PH_APP_SRC, PH_APP_FW, PH_APP_PLUGINS);
    };

    PROJ_CFGS = { isa = XCConfigurationList; buildConfigurations = (PROJ_DBG); };
    CORE_CFGS = { isa = XCConfigurationList; buildConfigurations = (CORE_DBG); };
    KIT_CFGS = { isa = XCConfigurationList; buildConfigurations = (KIT_DBG); };
    EXT_CFGS = { isa = XCConfigurationList; buildConfigurations = (EXT_DBG); };
    APP_CFGS = { isa = XCConfigurationList; buildConfigurations = (APP_DBG); };

    PROJ_DBG = {
      isa = XCBuildConfiguration;
      name = Debug;
      baseConfigurationReference = REF_XCCONFIG;
      buildSettings = { IPHONEOS_DEPLOYMENT_TARGET = 16.0; SWIFT_VERSION = 5.0; };
    };
    CORE_DBG = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = { PRODUCT_NAME = CoreStatic; };
    };
    KIT_DBG = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = { PRODUCT_NAME = MyKit; DEFINES_MODULE = YES; };
    };
    EXT_DBG = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = {
        PRODUCT_NAME = MyExt;
        INFOPLIST_FILE = MyExt/Info.plist;
        PRODUCT_BUNDLE_IDENTIFIER = "com.acme.nativeapp.myext";
      };
    };
    APP_DBG = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = {
        PRODUCT_NAME = NativeApp;
        GENERATE_INFOPLIST_FILE = YES;
        INFOPLIST_KEY_CFBundleDisplayName = "Native App";
        PRODUCT_BUNDLE_IDENTIFIER = "com.acme.nativeapp";
      };
    };
  };
}
''');

      final project = SwiftProject(
        root: root,
        kind: SwiftProjectKind.xcodeProject,
        containerPath: xcodeproj,
        iosDeploymentTarget: '16.0',
      );
      final simBuilder = createBuilder(harness.simulatorTarget());
      final result = await simBuilder.build(
        project,
        options: const SwiftBuildOptions(),
      );

      expect(result.bundleId, 'com.acme.nativeapp');
      expect(Directory(result.outputPath).existsSync(), isTrue);

      // Verify embedded dynamic frameworks (built MyKit + simulator Analytics.framework).
      expect(
        Directory(
          ctx.join(result.outputPath, 'Frameworks', 'MyKit.framework'),
        ).existsSync(),
        isTrue,
      );
      expect(
        Directory(
          ctx.join(result.outputPath, 'Frameworks', 'Analytics.framework'),
        ).existsSync(),
        isTrue,
      );
      // Embedded headers stripped from app's Frameworks/*.framework.
      expect(
        Directory(
          ctx.join(
            result.outputPath,
            'Frameworks',
            'Analytics.framework',
            'Headers',
          ),
        ).existsSync(),
        isFalse,
      );
      // App extension embedded into PlugIns/MyExt.appex.
      expect(
        Directory(
          ctx.join(result.outputPath, 'PlugIns', 'MyExt.appex'),
        ).existsSync(),
        isTrue,
      );

      // Verify topological build order: llvm-ar (CoreStatic) runs before MyKit & NativeApp link.
      final arIdx = harness.processHandler.invocations.indexWhere(
        (i) => ctx.basenameWithoutExtension(i.executable) == 'llvm-ar',
      );
      final appSwiftIdx = harness.processHandler.invocations.indexWhere(
        (i) =>
            ctx.basenameWithoutExtension(i.executable) == 'swiftc' &&
            i.arguments.contains(appSwift),
      );
      expect(arIdx, greaterThanOrEqualTo(0));
      expect(arIdx, lessThan(appSwiftIdx));

      // Verify conditional [sdk=iphonesimulator*] and recursive Vendor/** expanded.
      final kitSwiftCompile = harness.processHandler.invocations.firstWhere(
        (i) =>
            ctx.basenameWithoutExtension(i.executable) == 'swiftc' &&
            i.arguments.contains(ctx.join(kitDir, 'Kit.swift')),
      );
      expect(
        kitSwiftCompile.arguments,
        contains('-I${ctx.join(kitDir, 'Vendor', 'Inc')}'),
      );
      expect(kitSwiftCompile.arguments, containsAllInOrder(['-D', 'SIM_ONLY']));

      // Verify shell script phase logged clear warning.
      expect(
        harness.logOutput.stderrLines.join('\n'),
        contains('PBXShellScriptBuildPhase'),
      );

      // Verify simulator AdHocSigner signed main binary, framework, and .appex.
      for (final bin in [
        ctx.join(result.outputPath, 'NativeApp'),
        ctx.join(result.outputPath, 'Frameworks', 'MyKit.framework', 'MyKit'),
        ctx.join(
          result.outputPath,
          'Frameworks',
          'Analytics.framework',
          'Analytics',
        ),
        ctx.join(result.outputPath, 'PlugIns', 'MyExt.appex', 'MyExt'),
      ]) {
        expect(
          hasMachOCodeSignature(File(bin).readAsBytesSync()),
          isTrue,
          reason: 'Expected ad-hoc signature on $bin',
        );
      }

      // Verify XML Info.plist carries GENERATE_INFOPLIST_FILE display name.
      final appPlistXml = File(
        ctx.join(result.outputPath, 'Info.plist'),
      ).readAsStringSync();
      expect(appPlistXml, startsWith('<?xml'));
      final appPlist =
          PropertyListSerialization.propertyListWithString(appPlistXml)
              as Map<Object?, Object?>;
      expect(appPlist['CFBundleDisplayName'], 'Native App');

      // Rebuild with installed aggregates. A singleton app aggregate must
      // never supply inputs to the extension or its sibling targets.
      File(ctx.join(root, 'Podfile')).createSync();
      for (final hosts in [
        const ['NativeApp'],
        const ['NativeApp', 'MyExt'],
        const ['CoreStatic'],
        const ['NativeApp', 'MyExt', 'CoreStatic', 'MyKit'],
      ]) {
        final pods = ctx.join(root, 'Pods');
        final targets = StringBuffer();
        for (final host in hosts) {
          final name = 'Pods-$host';
          final shared = host == 'MyExt' ? '' : '-lz -framework Security';
          Directory(
            ctx.join(pods, '${host}Search'),
          ).createSync(recursive: true);
          targets.writeln('''
    $host = { isa = PBXNativeTarget; name = "$name"; buildConfigurationList = CFG_$host; };
    CFG_$host = { isa = XCConfigurationList; buildConfigurations = (DBG_$host); };
    DBG_$host = { isa = XCBuildConfiguration; name = Debug; buildSettings = { OTHER_LDFLAGS = "-l$host $shared"; FRAMEWORK_SEARCH_PATHS = "${host}Search"; }; };
''');
          File(ctx.join(pods, '$host.txt')).createSync(recursive: true);
          File(
              ctx.join(
                pods,
                'Target Support Files',
                name,
                '$name-resources-Debug-input-files.xcfilelist',
              ),
            )
            ..parent.createSync(recursive: true)
            ..writeAsStringSync(
              r'${PODS_ROOT}/'
              '$host.txt',
            );
        }
        File(ctx.join(pods, 'Pods.xcodeproj', 'project.pbxproj'))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('''
{ rootObject = PROJ; objects = {
    PROJ = { isa = PBXProject; targets = (${hosts.join(', ')}); };
    $targets
}; }
''');
        harness.processHandler.invocations.clear();
        final rebuilt = await simBuilder.build(
          project,
          options: const SwiftBuildOptions(),
          installedPodsDirectory: root,
        );
        final app = rebuilt.outputPath;
        final ext = ctx.join(app, 'PlugIns', 'MyExt.appex');
        expect(
          File(ctx.join(app, 'NativeApp.txt')).existsSync(),
          hosts.contains('NativeApp'),
        );
        expect(File(ctx.join(ext, 'NativeApp.txt')).existsSync(), isFalse);
        expect(File(ctx.join(app, 'MyExt.txt')).existsSync(), isFalse);
        expect(
          File(ctx.join(ext, 'MyExt.txt')).existsSync(),
          hosts.contains('MyExt'),
        );
        final calls = harness.processHandler.invocations;
        if (!hosts.contains('NativeApp')) {
          expect(File(ctx.join(app, 'CoreStatic.txt')).existsSync(), isTrue);
          final consumers = calls.where(
            (i) => i.arguments.contains('-lCoreStatic'),
          );
          expect(consumers, hasLength(2));
          for (final link in consumers) {
            expect(link.arguments, contains('-lz'));
            expect(link.arguments.join(' '), contains('CoreStaticSearch'));
          }
          continue;
        }
        final appLink = calls.singleWhere(
          (i) => i.arguments.contains('-lNativeApp'),
        );
        expect(appLink.arguments, isNot(contains('-lMyExt')));
        expect(
          calls.where((i) => i.arguments.contains('-lMyExt')),
          hasLength(hosts.contains('MyExt') ? 1 : 0),
        );
        if (hosts.contains('CoreStatic')) {
          final kit = ctx.join(app, 'Frameworks', 'MyKit.framework');
          expect(File(ctx.join(app, 'CoreStatic.txt')).existsSync(), isTrue);
          expect(File(ctx.join(kit, 'CoreStatic.txt')).existsSync(), isTrue);
          expect(File(ctx.join(kit, 'MyKit.txt')).existsSync(), isTrue);
          expect(File(ctx.join(app, 'MyKit.txt')).existsSync(), isFalse);
          final kitLink = calls.singleWhere(
            (i) => i.arguments.contains('-lMyKit'),
          );
          for (final link in [appLink, kitLink]) {
            for (final flag in ['-lCoreStatic', '-lz', 'Security']) {
              expect(link.arguments.where((arg) => arg == flag), hasLength(1));
            }
            expect(link.arguments.join(' '), contains('CoreStaticSearch'));
          }
          expect(appLink.arguments.join(' '), isNot(contains('MyKitSearch')));
        }
      }
    },
  );

  test(
    'builds .xcworkspace with custom .xcscheme configuration, cross-project PBXContainerItemProxy, and SwiftPM deps in release mode',
    () async {
      final ctx = harness.paths;
      final root = ctx.join(harness.rootDir.path, 'WsApp');
      final wsDir = ctx.join(root, 'WsApp.xcworkspace');
      final coreProj = ctx.join(root, 'CorePkg', 'CoreProj.xcodeproj');
      final appProj = ctx.join(root, 'AppProj', 'AppProj.xcodeproj');
      final localSwiftPkg = ctx.join(root, 'Packages', 'LocalKit');
      Directory(
        ctx.join(wsDir, 'xcshareddata', 'xcschemes'),
      ).createSync(recursive: true);
      Directory(coreProj).createSync(recursive: true);
      Directory(appProj).createSync(recursive: true);
      Directory(localSwiftPkg).createSync(recursive: true);

      File(ctx.join(root, 'CorePkg', 'Core.swift'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('public let v = 1\n');
      File(ctx.join(root, 'AppProj', 'main.swift'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('import CoreProj\n');

      File(ctx.join(wsDir, 'contents.xcworkspacedata')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<Workspace version="1.0">
  <FileRef location="group:CorePkg/CoreProj.xcodeproj"/>
  <FileRef location="group:AppProj/AppProj.xcodeproj"/>
</Workspace>
''');

      File(
        ctx.join(wsDir, 'xcshareddata', 'xcschemes', 'CustomScheme.xcscheme'),
      ).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
    <BuildActionEntries>
      <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
        <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="APP_TGT" BuildableName="WsApp.app" BlueprintName="WsApp" ReferencedContainer="container:../AppProj/AppProj.xcodeproj"/>
      </BuildActionEntry>
    </BuildActionEntries>
  </BuildAction>
  <LaunchAction buildConfiguration="DevDebug">
    <BuildableProductRunnable>
      <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="APP_TGT" BuildableName="WsApp.app" BlueprintName="WsApp" ReferencedContainer="container:../AppProj/AppProj.xcodeproj"/>
    </BuildableProductRunnable>
  </LaunchAction>
  <ArchiveAction buildConfiguration="AppStoreRelease" revealArchiveInOrganizer="YES"/>
</Scheme>
''');

      File(ctx.join(coreProj, 'project.pbxproj')).writeAsStringSync('''
{
  rootObject = CORE_ROOT;
  objects = {
    CORE_ROOT = { isa = PBXProject; buildConfigurationList = C_CFGS; targets = (CORE_TGT); };
    REF_C_SW = { isa = PBXFileReference; path = Core.swift; sourceTree = "<group>"; };
    BF_C_SW = { isa = PBXBuildFile; fileRef = REF_C_SW; };
    PH_C_SRC = { isa = PBXSourcesBuildPhase; files = (BF_C_SW); };
    PROD_CORE = { isa = PBXFileReference; path = libCoreProj.a; sourceTree = BUILT_PRODUCTS_DIR; };
    CORE_TGT = {
      isa = PBXNativeTarget;
      name = CoreProj;
      productName = CoreProj;
      productType = "com.apple.product-type.library.static";
      productReference = PROD_CORE;
      buildConfigurationList = C_CFGS;
      buildPhases = (PH_C_SRC);
    };
    C_CFGS = { isa = XCConfigurationList; buildConfigurations = (C_REL); };
    C_REL = {
      isa = XCBuildConfiguration;
      name = AppStoreRelease;
      buildSettings = { PRODUCT_NAME = CoreProj; IPHONEOS_DEPLOYMENT_TARGET = 17.0; };
    };
  };
}
''');

      File(ctx.join(appProj, 'project.pbxproj')).writeAsStringSync('''
{
  rootObject = APP_ROOT;
  objects = {
    APP_ROOT = {
      isa = PBXProject;
      buildConfigurationList = A_CFGS;
      targets = (APP_TGT);
      packageReferences = (PKG_LOCAL, PKG_REMOTE);
    };
    PKG_LOCAL = { isa = XCLocalSwiftPackageReference; relativePath = ../Packages/LocalKit; };
    PKG_REMOTE = {
      isa = XCRemoteSwiftPackageReference;
      repositoryURL = "https://example.com/SnapKit.git";
      requirement = { kind = upToNextMajorVersion; minimumVersion = 5.6.0; };
    };
    SPM_LOCAL = {
      isa = XCSwiftPackageProductDependency;
      package = PKG_LOCAL;
      productName = LocalKit;
    };
    SPM_REMOTE = {
      isa = XCSwiftPackageProductDependency;
      package = PKG_REMOTE;
      productName = SnapKit;
    };
    PROXY_CORE = {
      isa = PBXContainerItemProxy;
      containerPortal = REF_CORE_PROJ;
      remoteGlobalIDString = CORE_TGT;
      remoteInfo = CoreProj;
    };
    REF_CORE_PROJ = { isa = PBXFileReference; path = ../CorePkg/CoreProj.xcodeproj; sourceTree = "<group>"; };
    DEP_CROSS_CORE = { isa = PBXTargetDependency; name = CoreProj; targetProxy = PROXY_CORE; };
    REF_A_SW = { isa = PBXFileReference; path = main.swift; sourceTree = "<group>"; };
    BF_A_SW = { isa = PBXBuildFile; fileRef = REF_A_SW; };
    PH_A_SRC = { isa = PBXSourcesBuildPhase; files = (BF_A_SW); };
    PROD_A = { isa = PBXFileReference; path = WsApp.app; sourceTree = BUILT_PRODUCTS_DIR; };
    APP_TGT = {
      isa = PBXNativeTarget;
      name = WsApp;
      productName = WsApp;
      productType = "com.apple.product-type.application";
      productReference = PROD_A;
      buildConfigurationList = A_CFGS;
      dependencies = (DEP_CROSS_CORE);
      packageProductDependencies = (SPM_LOCAL, SPM_REMOTE);
      buildPhases = (PH_A_SRC);
    };
    A_CFGS = { isa = XCConfigurationList; buildConfigurations = (A_REL); };
    A_REL = {
      isa = XCBuildConfiguration;
      name = AppStoreRelease;
      buildSettings = {
        PRODUCT_NAME = WsApp;
        GENERATE_INFOPLIST_FILE = YES;
        PRODUCT_BUNDLE_IDENTIFIER = "com.example.wsapp";
        IPHONEOS_DEPLOYMENT_TARGET = 17.0;
      };
    };
  };
}
''');

      final project = SwiftProject(
        root: root,
        kind: SwiftProjectKind.xcodeWorkspace,
        containerPath: wsDir,
        scheme: 'CustomScheme',
        iosDeploymentTarget: '17.0',
      );
      final iphoneBuilder = createBuilder(harness.iphoneTarget());
      final result = await iphoneBuilder.build(
        project,
        options: const SwiftBuildOptions(
          configuration: SwiftConfiguration.release,
          scheme: 'CustomScheme',
        ),
      );

      expect(result.bundleId, 'com.example.wsapp');
      // The packages are linked into the app, not embedded beside it.
      final frameworks = Directory(ctx.join(result.outputPath, 'Frameworks'));
      expect(
        [
          if (frameworks.existsSync())
            for (final entry in frameworks.listSync()) ctx.basename(entry.path),
        ].where((name) => name.contains('AppPackageDependencies')),
        isEmpty,
      );
      final linked = [
        for (final invocation in harness.processHandler.invocations)
          for (final argument in invocation.arguments)
            if (argument.endsWith('libAppPackageDependencies.a')) argument,
      ];
      expect(linked, isNotEmpty);

      // Verify synthesized SwiftPM deps manifest included both local & remote deps and ran release config.
      final swiftBuildCall = harness.processHandler.invocations.firstWhere(
        (i) =>
            i.arguments.any((arg) => arg.contains('xcode-swiftpm-deps')) &&
            i.arguments.contains('--configuration'),
      );
      expect(
        swiftBuildCall.arguments,
        containsAllInOrder(['--configuration', 'release']),
      );

      final wrapperDir = ctx.join(
        harness.iphoneTarget().intermediatesDirectory(root),
        'xcode-swiftpm-deps',
      );
      final sources = ctx.join(wrapperDir, 'Sources');
      expect(
        Directory(
          ctx.join(sources, 'AppPackageDependencies', 'include'),
        ).existsSync(),
        isTrue,
      );
      expect(
        Directory(ctx.join(sources, 'XcrossModuleWarmup')).existsSync(),
        isFalse,
      );
      expect(
        harness.processHandler.invocations.any(
          (i) => i.arguments.contains('XcrossModuleWarmup'),
        ),
        isFalse,
      );
      final wrapperManifest = File(
        ctx.join(wrapperDir, 'Package.swift'),
      ).readAsStringSync();
      expect(wrapperManifest, contains('platforms: [.iOS("17.0")]'));
      expect(wrapperManifest, isNot(contains('.iOS(.v')));
      expect(wrapperManifest, contains('https://example.com/SnapKit.git'));
      expect(wrapperManifest, contains('LocalKit'));
    },
  );

  test(
    'native Pods xcconfig preserves host flags without generated linkage',
    () async {
      final root = harness.rootDir.path;
      final ctx = harness.paths;
      const path =
          'Pods/Target Support Files/Pods-Widget/Pods-Widget.debug.xcconfig';
      File(ctx.join(root, path))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(r'''
GCC_PREPROCESSOR_DEFINITIONS = $(inherited) WIDGET=1 COCOAPODS=1
OTHER_CFLAGS = $(inherited) -fmodule-map-file="stale path" -fno-common
OTHER_CPLUSPLUSFLAGS = -std=c++20 -fmodule-map-file=stale
OTHER_SWIFT_FLAGS = $(inherited) -D COCOAPODS -Xcc -fmodule-map-file="stale path" -Xcc -DWIDGET -DHOST
OTHER_LDFLAGS = $(inherited) -framework Pods_Widget -lStale
FRAMEWORK_SEARCH_PATHS = /stale
''');
      final project = PbxProject.parse(r'''
{ rootObject = PROJ; objects = {
  PROJ = { isa = PBXProject; targets = (EXT); buildConfigurationList = PC; };
  PC = { isa = XCConfigurationList; buildConfigurations = (P); };
  P = { isa = XCBuildConfiguration; name = Debug; buildSettings = { OTHER_LDFLAGS = "-lz"; OTHER_CFLAGS = "-DPROJECT"; }; };
  EXT = { isa = PBXNativeTarget; name = Widget; buildConfigurationList = TC; };
  TC = { isa = XCConfigurationList; buildConfigurations = (T); };
  T = { isa = XCBuildConfiguration; name = Debug; baseConfigurationReference = REF; buildSettings = {
    OTHER_SWIFT_FLAGS = "$(inherited) -DTARGET";
    OTHER_LDFLAGS = "$(inherited) -lc++";
  }; };
  REF = { isa = PBXFileReference; path = "Pods/Target Support Files/Pods-Widget/Pods-Widget.debug.xcconfig"; sourceTree = "<group>"; };
}; }
''', projectDirectory: root);
      final target = harness.simulatorTarget();
      final settings =
          await XcodeBuildSettingsEvaluator(
            fileSystem: harness.host.fileSystem,
            paths: ctx,
          ).evaluate(
            project: project,
            target: project.targetById('EXT')!,
            targetPolicy: target,
            configurationName: 'Debug',
            builtProductsDir: ctx.join(root, 'built'),
            derivedDir: ctx.join(root, 'derived'),
            sdkPath: harness.resolveSyncFixtureToolchain(target).sdkPath,
            nativePods: true,
          );
      expect(settings.list('GCC_PREPROCESSOR_DEFINITIONS'), [
        'WIDGET=1',
        'COCOAPODS=1',
      ]);
      expect(settings.list('OTHER_CFLAGS'), ['-DPROJECT', '-fno-common']);
      expect(settings.list('OTHER_CPLUSPLUSFLAGS'), ['-std=c++20']);
      expect(settings.list('OTHER_SWIFT_FLAGS'), [
        '-Xcc',
        '-DWIDGET',
        '-DHOST',
        '-DTARGET',
      ]);
      expect(settings.list('OTHER_LDFLAGS'), ['-lz', '-lc++']);
      expect(settings.list('FRAMEWORK_SEARCH_PATHS'), isEmpty);
    },
  );

  test(
    r'XcodeBuildSettingsEvaluator expands $(VAR) before splitting lists, preserves Windows backslashes, and computes PRODUCT_MODULE_NAME after overrides',
    () async {
      final ctx = harness.paths;
      final root = ctx.join(harness.rootDir.path, 'settings-eval');
      final xcodeproj = ctx.join(root, 'Demo.xcodeproj');
      Directory(xcodeproj).createSync(recursive: true);

      File(ctx.join(root, 'Base.xcconfig')).writeAsStringSync(r'''
HEADER_SEARCH_PATHS = "$(SRCROOT)/My Headers"
PRODUCT_NAME = BaseName
''');

      const pbxContents = r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 56;
  rootObject = PROJ;
  objects = {
    PROJ = {
      isa = PBXProject;
      buildConfigurationList = P_CFGS;
      targets = (APP_TGT);
    };
    REF_XCC = { isa = PBXFileReference; path = Base.xcconfig; sourceTree = "<group>"; };
    APP_TGT = {
      isa = PBXNativeTarget;
      name = DemoApp;
      productName = InitialName;
      productType = "com.apple.product-type.application";
      buildConfigurationList = T_CFGS;
      buildPhases = ();
    };
    P_CFGS = { isa = XCConfigurationList; buildConfigurations = (P_DBG); };
    T_CFGS = { isa = XCConfigurationList; buildConfigurations = (T_DBG); };
    P_DBG = {
      isa = XCBuildConfiguration;
      name = Debug;
      baseConfigurationReference = REF_XCC;
      buildSettings = {
        PRODUCT_NAME = "Ignored Project Name";
      };
    };
    T_DBG = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = {
        PRODUCT_NAME = "Overridden App";
        HEADER_SEARCH_PATHS = (
          "$(inherited)",
          "\"$(SRCROOT)/Extra Headers\"",
        );
        OTHER_CFLAGS = "\"'-I$(SRCROOT)/Vendor Inc'\" -DFOO=1";
        "INFOPLIST_KEY_UILaunchStoryboardName~iphone" = "PhoneLaunch";
      };
    };
  };
}
''';
      final pbx = PbxProject.parse(pbxContents, projectDirectory: root);
      final target = harness.simulatorTarget();
      final evaluator = XcodeBuildSettingsEvaluator(
        fileSystem: harness.host.fileSystem,
        paths: ctx,
      );
      final resolved = await evaluator.evaluate(
        project: pbx,
        target: pbx.targetById('APP_TGT')!,
        targetPolicy: target,
        configurationName: 'Debug',
        builtProductsDir: ctx.join(root, 'built'),
        derivedDir: ctx.join(root, 'derived'),
        sdkPath: harness.resolveSyncFixtureToolchain(target).sdkPath,
      );

      expect(resolved.string('PRODUCT_NAME'), 'Overridden App');
      expect(resolved.string('PRODUCT_MODULE_NAME'), 'Overridden_App');
      expect(resolved.list('HEADER_SEARCH_PATHS'), [
        '$root/My Headers',
        '$root/Extra Headers',
      ]);
      expect(resolved.list('OTHER_CFLAGS'), [
        "'-I$root/Vendor Inc'",
        '-DFOO=1',
      ]);
      expect(
        resolved.string('INFOPLIST_KEY_UILaunchStoryboardName~iphone'),
        'PhoneLaunch',
      );
      expect(
        SwiftBuildHelpers.tokenizeShellWords(
          r'"C:\Work\My Headers" C:\Sdk\Inc',
        ),
        [r'C:\Work\My Headers', r'C:\Sdk\Inc'],
      );
    },
  );

  test('tokenizeShellWords unescapes quotes and keeps path separators', () {
    for (final (raw, tokens) in [
      (r'NAME=\"fcm\" V=\"17.2.0\"', ['NAME="fcm"', 'V="17.2.0"']),
      (r'"NAME=\"two words\"" B=1', ['NAME="two words"', 'B=1']),
      (r"""'NAME=\"raw\"' C=\'x\'""", [r'NAME=\"raw\"', "C='x'"]),
      (r'NAME=\\\"twice\\\"', [r'NAME=\"twice\"']),
      (r'"C:\My Headers\"', [r'C:\My Headers\']),
      (r'"C:\My Headers\" "D:\B C\"', [r'C:\My Headers\', r'D:\B C\']),
      (r'-I"C:\A B\" N=\"x\"', [r'-IC:\A B\', 'N="x"']),
      (r'"\\srv\a b\" "x y"', [r'\\srv\a b\', 'x y']),
      (r'"C:\My Headers\\" D:\x', [r'C:\My Headers\', r'D:\x']),
      (r'\\server\share C:\a\', [r'\\server\share', r'C:\a\']),
      (r'"C:\open', [r'C:\open']),
      (r'"C:\open\', [r'C:\open\']),
    ]) {
      expect(SwiftBuildHelpers.tokenizeShellWords(raw), tokens, reason: raw);
    }
  });

  test(
    'XcframeworkResolver detects dynamic vs static inside fat 0xCAFEBABE Mach-O slices',
    () {
      final ctx = harness.paths;
      final fatDyn = fatDynamicMachOFixture();
      final fatArch = fatArchiveFixture();
      expect(XcframeworkResolver.isDynamicMachOBytes(fatDyn), isTrue);
      expect(XcframeworkResolver.isDynamicMachOBytes(fatArch), isFalse);

      final xcfwRoot = ctx.join(harness.rootDir.path, 'FatSim.xcframework');
      final fwBin = ctx.join(
        xcfwRoot,
        'ios-arm64_x86_64-simulator',
        'FatSim.framework',
        'FatSim',
      );
      File(fwBin)
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(fatDyn);
      File(ctx.join(xcfwRoot, 'Info.plist')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>AvailableLibraries</key>
  <array>
    <dict>
      <key>LibraryIdentifier</key><string>ios-arm64_x86_64-simulator</string>
      <key>LibraryPath</key><string>FatSim.framework</string>
      <key>SupportedArchitectures</key><array><string>arm64</string><string>x86_64</string></array>
      <key>SupportedPlatform</key><string>ios</string>
      <key>SupportedPlatformVariant</key><string>simulator</string>
    </dict>
  </array>
</dict>
</plist>
''');

      final resolver = XcframeworkResolver(
        fileSystem: harness.host.fileSystem,
        paths: ctx,
      );
      final slice = resolver.resolve(
        xcfwRoot,
        target: harness.simulatorTarget(),
      );
      expect(slice.kind, XcframeworkSliceKind.framework);
      expect(slice.isDynamicBinary, isTrue);
    },
  );

  test(
    'XcodeProjectBuilder propagates linksSwift and static framework transitive deps, embeds fat xcframework, scopes subtarget CopyFiles resources, wires appex entitlements, and resolves UILaunchStoryboardName~iphone',
    () async {
      final ctx = harness.paths;
      final root = ctx.join(harness.rootDir.path, 'xc-hardening');
      final xcodeproj = ctx.join(root, 'Hardened.xcodeproj');
      Directory(xcodeproj).createSync(recursive: true);

      File(ctx.join(root, 'StaticSwiftKit', 'Api.swift'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('public func swiftKitReady() {}\n');
      File(ctx.join(root, 'HostObjcApp', 'main.m'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('int main(void) { return 0; }\n');
      File(ctx.join(root, 'WidgetExt', 'Widget.swift'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('struct Widget {}\n');
      File(
        ctx.join(root, 'WidgetExt', 'WidgetNote.txt'),
      ).writeAsStringSync('extension-only-note');
      File(ctx.join(root, 'WidgetExt', 'Info.plist')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>NSExtension</key>
  <dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict>
</dict>
</plist>
''');
      File(
        ctx.join(root, 'WidgetExt', 'Widget.entitlements'),
      ).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.application-groups</key>
  <array><string>group.com.acme.xc</string></array>
</dict>
</plist>
''');

      const storyboardXml = '''
<?xml version="1.0" encoding="UTF-8"?>
<document type="com.apple.InterfaceBuilder3.CocoaTouch.Storyboard.XIB" version="3.0" initialViewController="VC1">
  <scenes>
    <scene sceneID="S1">
      <objects>
        <viewController id="VC1" sceneMemberID="viewController">
          <view key="view" id="V1">
            <color key="backgroundColor" white="1" alpha="1" colorSpace="calibratedWhite"/>
          </view>
        </viewController>
      </objects>
    </scene>
  </scenes>
</document>
''';
      File(
        ctx.join(root, 'HostObjcApp', 'Main.storyboard'),
      ).writeAsStringSync(storyboardXml);
      File(
        ctx.join(root, 'HostObjcApp', 'PhoneLaunch.storyboard'),
      ).writeAsStringSync(storyboardXml);

      // Universal/fat dynamic .xcframework slice (ios-arm64).
      final xcfwDir = ctx.join(root, 'Vendors', 'FatDyn.xcframework');
      File(ctx.join(xcfwDir, 'ios-arm64', 'FatDyn.framework', 'FatDyn'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(fatDynamicMachOFixture());
      File(ctx.join(xcfwDir, 'Info.plist')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>AvailableLibraries</key>
  <array>
    <dict>
      <key>LibraryIdentifier</key><string>ios-arm64</string>
      <key>LibraryPath</key><string>FatDyn.framework</string>
      <key>SupportedArchitectures</key><array><string>arm64</string></array>
      <key>SupportedPlatform</key><string>ios</string>
    </dict>
  </array>
</dict>
</plist>
''');

      File(ctx.join(xcodeproj, 'project.pbxproj')).writeAsStringSync(r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 56;
  rootObject = PROJ;
  objects = {
    PROJ = {
      isa = PBXProject;
      buildConfigurationList = P_CFGS;
      targets = (TGT_KIT, TGT_EXT, TGT_APP);
    };
    REF_KIT_SW = { isa = PBXFileReference; path = StaticSwiftKit/Api.swift; sourceTree = "<group>"; };
    REF_APP_M = { isa = PBXFileReference; path = HostObjcApp/main.m; sourceTree = "<group>"; };
    REF_SB_MAIN = { isa = PBXFileReference; path = HostObjcApp/Main.storyboard; sourceTree = "<group>"; };
    REF_SB_PHONE = { isa = PBXFileReference; path = HostObjcApp/PhoneLaunch.storyboard; sourceTree = "<group>"; };
    REF_EXT_SW = { isa = PBXFileReference; path = WidgetExt/Widget.swift; sourceTree = "<group>"; };
    REF_EXT_NOTE = { isa = PBXFileReference; path = WidgetExt/WidgetNote.txt; sourceTree = "<group>"; };
    REF_XCFW = { isa = PBXFileReference; path = Vendors/FatDyn.xcframework; lastKnownFileType = wrapper.xcframework; sourceTree = "<group>"; };
    REF_SYS_CL = { isa = PBXFileReference; name = CoreLocation.framework; path = System/Library/Frameworks/CoreLocation.framework; sourceTree = SDKROOT; };
    REF_SYS_SK = { isa = PBXFileReference; name = StoreKit.framework; path = System/Library/Frameworks/StoreKit.framework; sourceTree = SDKROOT; };
    REF_SYS_Z = { isa = PBXFileReference; name = libz.tbd; path = usr/lib/libz.tbd; sourceTree = SDKROOT; };
    PROD_KIT = { isa = PBXFileReference; path = StaticSwiftKit.framework; sourceTree = BUILT_PRODUCTS_DIR; };
    PROD_EXT = { isa = PBXFileReference; path = WidgetExt.appex; sourceTree = BUILT_PRODUCTS_DIR; };
    PROD_APP = { isa = PBXFileReference; path = HostObjcApp.app; sourceTree = BUILT_PRODUCTS_DIR; };

    BF_KIT_SW = { isa = PBXBuildFile; fileRef = REF_KIT_SW; };
    BF_KIT_CL = { isa = PBXBuildFile; fileRef = REF_SYS_CL; };
    BF_KIT_SK = { isa = PBXBuildFile; fileRef = REF_SYS_SK; settings = { ATTRIBUTES = (Weak, ); }; };
    BF_KIT_Z = { isa = PBXBuildFile; fileRef = REF_SYS_Z; };
    BF_APP_M = { isa = PBXBuildFile; fileRef = REF_APP_M; };
    BF_APP_SB1 = { isa = PBXBuildFile; fileRef = REF_SB_MAIN; };
    BF_APP_SB2 = { isa = PBXBuildFile; fileRef = REF_SB_PHONE; };
    BF_APP_KIT = { isa = PBXBuildFile; fileRef = PROD_KIT; };
    BF_APP_XCFW = { isa = PBXBuildFile; fileRef = REF_XCFW; };
    BF_APP_EXT = { isa = PBXBuildFile; fileRef = PROD_EXT; };
    BF_EXT_SW = { isa = PBXBuildFile; fileRef = REF_EXT_SW; };
    BF_EXT_NOTE = { isa = PBXBuildFile; fileRef = REF_EXT_NOTE; };

    DEP_KIT = { isa = PBXTargetDependency; target = TGT_KIT; };
    DEP_EXT = { isa = PBXTargetDependency; target = TGT_EXT; };

    PH_KIT_SRC = { isa = PBXSourcesBuildPhase; files = (BF_KIT_SW); };
    PH_KIT_FW = { isa = PBXFrameworksBuildPhase; files = (BF_KIT_CL, BF_KIT_SK, BF_KIT_Z); };
    PH_EXT_SRC = { isa = PBXSourcesBuildPhase; files = (BF_EXT_SW); };
    PH_EXT_COPY = { isa = PBXCopyFilesBuildPhase; dstSubfolderSpec = 7; dstPath = ""; files = (BF_EXT_NOTE); };
    PH_APP_SRC = { isa = PBXSourcesBuildPhase; files = (BF_APP_M); };
    PH_APP_RES = { isa = PBXResourcesBuildPhase; files = (BF_APP_SB1, BF_APP_SB2); };
    PH_APP_FW = { isa = PBXFrameworksBuildPhase; files = (BF_APP_KIT, BF_APP_XCFW); };
    PH_APP_PLUGINS = { isa = PBXCopyFilesBuildPhase; dstSubfolderSpec = 13; dstPath = ""; files = (BF_APP_EXT); };

    TGT_KIT = {
      isa = PBXNativeTarget;
      name = StaticSwiftKit;
      productName = StaticSwiftKit;
      productReference = PROD_KIT;
      productType = "com.apple.product-type.framework";
      buildConfigurationList = KIT_CFGS;
      buildPhases = (PH_KIT_SRC, PH_KIT_FW);
    };
    TGT_EXT = {
      isa = PBXNativeTarget;
      name = WidgetExt;
      productName = WidgetExt;
      productReference = PROD_EXT;
      productType = "com.apple.product-type.app-extension";
      buildConfigurationList = EXT_CFGS;
      buildPhases = (PH_EXT_SRC, PH_EXT_COPY);
    };
    TGT_APP = {
      isa = PBXNativeTarget;
      name = HostObjcApp;
      productName = HostObjcApp;
      productReference = PROD_APP;
      productType = "com.apple.product-type.application";
      buildConfigurationList = APP_CFGS;
      buildPhases = (PH_APP_SRC, PH_APP_RES, PH_APP_FW, PH_APP_PLUGINS);
      dependencies = (DEP_KIT, DEP_EXT);
    };

    P_CFGS = { isa = XCConfigurationList; buildConfigurations = (P_REL); };
    KIT_CFGS = { isa = XCConfigurationList; buildConfigurations = (KIT_REL); };
    EXT_CFGS = { isa = XCConfigurationList; buildConfigurations = (EXT_REL); };
    APP_CFGS = { isa = XCConfigurationList; buildConfigurations = (APP_REL); };

    P_REL = { isa = XCBuildConfiguration; name = Release; buildSettings = { IPHONEOS_DEPLOYMENT_TARGET = 16.0; }; };
    KIT_REL = { isa = XCBuildConfiguration; name = Release; buildSettings = { MACH_O_TYPE = staticlib; }; };
    EXT_REL = {
      isa = XCBuildConfiguration;
      name = Release;
      buildSettings = {
        PRODUCT_BUNDLE_IDENTIFIER = "com.acme.xc.widget";
        INFOPLIST_FILE = "WidgetExt/Info.plist";
        CODE_SIGN_ENTITLEMENTS = "WidgetExt/Widget.entitlements";
      };
    };
    APP_REL = {
      isa = XCBuildConfiguration;
      name = Release;
      buildSettings = {
        GENERATE_INFOPLIST_FILE = YES;
        PRODUCT_BUNDLE_IDENTIFIER = "com.acme.xc";
        DEAD_CODE_STRIPPING = NO;
        "INFOPLIST_KEY_UILaunchStoryboardName~iphone" = "PhoneLaunch";
      };
    };
  };
}
''');

      final iphoneBuilder = createBuilder(harness.iphoneTarget());
      final result = await iphoneBuilder.build(
        SwiftProject(
          root: root,
          kind: SwiftProjectKind.xcodeProject,
          containerPath: xcodeproj,
          iosDeploymentTarget: '16.0',
        ),
        options: const SwiftBuildOptions(
          configuration: SwiftConfiguration.release,
        ),
      );

      // Pure-ObjC HostObjcApp must link via swiftc because StaticSwiftKit uses Swift,
      // and must receive StaticSwiftKit's transitive system libs / frameworks / weak frameworks.
      final appLinkCall = harness.processHandler.invocations.firstWhere((i) {
        final outIdx = i.arguments.indexOf('-o');
        return outIdx >= 0 &&
            outIdx + 1 < i.arguments.length &&
            ctx.basename(i.arguments[outIdx + 1]) == 'HostObjcApp';
      });
      expect(
        File(ctx.join(result.outputPath, 'HostObjcApp')).existsSync(),
        isTrue,
      );
      expect(ctx.basename(appLinkCall.executable), startsWith('swiftc'));
      expect(
        appLinkCall.arguments,
        containsAllInOrder(['-framework', 'CoreLocation']),
      );
      expect(
        appLinkCall.arguments,
        containsAllInOrder(['-weak_framework', 'StoreKit']),
      );
      expect(appLinkCall.arguments, contains('-lz'));
      expect(appLinkCall.arguments, isNot(contains('-dead_strip')));
      expect(appLinkCall.arguments, isNot(contains('--dead-strip-duplicates')));

      // Fat 0xCAFEBABE .xcframework must be embedded in Frameworks/.
      expect(
        File(
          ctx.join(
            result.outputPath,
            'Frameworks',
            'FatDyn.framework',
            'FatDyn',
          ),
        ).existsSync(),
        isTrue,
      );

      // Subtarget CopyFiles resources must land in PlugIns/WidgetExt.appex/, not root .app/.
      final extAppex = ctx.join(
        result.outputPath,
        'PlugIns',
        'WidgetExt.appex',
      );
      expect(File(ctx.join(extAppex, 'WidgetNote.txt')).existsSync(), isTrue);
      expect(
        File(ctx.join(result.outputPath, 'WidgetNote.txt')).existsSync(),
        isFalse,
      );

      // Extension XML Info.plist + Mach-O entitlements resolved via CODE_SIGN_ENTITLEMENTS.
      expect(
        AppExtensionEntitlements(
          fileSystem: harness.host.fileSystem,
          paths: harness.host.paths,
        ).appGroupsOf(extAppex),
        ['group.com.acme.xc'],
      );
      expect(
        MachOCodeSignature.embeddedEntitlementsXml(
          File(ctx.join(extAppex, 'WidgetExt')).readAsBytesSync(),
        ),
        contains('group.com.acme.xc'),
      );

      // UILaunchStoryboardName~iphone compiled PhoneLaunch.storyboardc rather than Main.storyboardc.
      expect(
        Directory(
          ctx.join(result.outputPath, 'PhoneLaunch.storyboardc'),
        ).existsSync(),
        isTrue,
      );
      expect(
        Directory(ctx.join(result.outputPath, 'Main.storyboardc')).existsSync(),
        isFalse,
      );
    },
  );

  test(
    'XcodeProjectBuilder syncs workspace Package.resolved, resolves workspace-level SwiftPM dependencies without explicit package ref, and passes moduleMapFiles to C/ObjC compilation',
    () async {
      late final SwiftBuilderFixtureHarness customHarness;
      late String customRoot;
      late String modMapPath;
      customHarness = SwiftBuilderFixtureHarness.create(
        onSwiftBuild: (args, outDir, scratchDir) {
          if (args.any(
            (a) =>
                a.contains('xcode-swiftpm-deps') ||
                a.contains('AppPackageDependencies'),
          )) {
            final c = customHarness.paths;
            File(
                c.join(
                  scratchDir,
                  'out',
                  'Intermediates.noindex',
                  'XCBuildData',
                  'deps.xcbuilddata',
                  'manifest.json',
                ),
              )
              ..parent.createSync(recursive: true)
              ..writeAsStringSync(
                jsonEncode({
                  'commands': {
                    'CompileC Demo': {
                      'args': ['clang', '-fmodule-map-file=$modMapPath'],
                    },
                    'Ld AppPackageDependencies': {
                      'args': [
                        'clang',
                        '-o',
                        c.join(
                          outDir,
                          'libAppPackageDependenciesLinkPlan.dylib',
                        ),
                      ],
                    },
                  },
                }),
              );
          }
        },
      );
      customRoot = customHarness.rootDir.path;
      try {
        final ctx = customHarness.paths;
        final root = ctx.join(customRoot, 'ws-swiftpm');
        final wsDir = ctx.join(root, 'App.xcworkspace');
        final hostProj = ctx.join(root, 'Host', 'Host.xcodeproj');
        final pkgsProj = ctx.join(root, 'Pkgs', 'Pkgs.xcodeproj');
        final localKit = ctx.join(root, 'Packages', 'LocalKit');
        modMapPath = ctx.join(localKit, 'module.modulemap');

        Directory(
          ctx.join(wsDir, 'xcshareddata', 'swiftpm'),
        ).createSync(recursive: true);
        Directory(
          ctx.join(hostProj, 'xcshareddata'),
        ).createSync(recursive: true);
        Directory(pkgsProj).createSync(recursive: true);
        Directory(localKit).createSync(recursive: true);

        const wsResolvedContents =
            '{"pins": [{"identity": "localkit"}], "version": 2}\n';
        File(
          ctx.join(wsDir, 'xcshareddata', 'swiftpm', 'Package.resolved'),
        ).writeAsStringSync(wsResolvedContents);
        File(modMapPath).writeAsStringSync('module LocalKit {}');
        File(ctx.join(localKit, 'Package.swift')).writeAsStringSync(
          '// swift-tools-version: 5.9\nimport PackageDescription\nlet package = Package(name: "LocalKit")\n',
        );

        File(ctx.join(wsDir, 'contents.xcworkspacedata')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<Workspace version = "1.0">
   <FileRef location = "group:Host/Host.xcodeproj"/>
   <FileRef location = "group:Pkgs/Pkgs.xcodeproj"/>
</Workspace>
''');

        File(ctx.join(pkgsProj, 'project.pbxproj')).writeAsStringSync(r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 56;
  rootObject = P_ROOT;
  objects = {
    P_ROOT = {
      isa = PBXProject;
      buildConfigurationList = P_CFGS;
      packageReferences = (PKG_LOC);
      targets = ();
    };
    PKG_LOC = { isa = XCLocalSwiftPackageReference; relativePath = ../Packages/LocalKit; };
    P_CFGS = { isa = XCConfigurationList; buildConfigurations = (P_DBG); };
    P_DBG = { isa = XCBuildConfiguration; name = Debug; buildSettings = {}; };
  };
}
''');

        File(
          ctx.join(root, 'Host', 'Bridge.m'),
        ).writeAsStringSync('void bridgeCall(void) {}\n');
        File(ctx.join(root, 'Host', 'App.swift')).writeAsStringSync(
          '@main struct WsHostApp { static func main() {} }\n',
        );
        File(ctx.join(hostProj, 'project.pbxproj')).writeAsStringSync(r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 56;
  rootObject = H_ROOT;
  objects = {
    H_ROOT = {
      isa = PBXProject;
      buildConfigurationList = H_CFGS;
      targets = (H_TGT);
    };
    DEP_WS_PKG = {
      isa = XCSwiftPackageProductDependency;
      productName = LocalKit;
    };
    REF_M = { isa = PBXFileReference; path = Bridge.m; sourceTree = "<group>"; };
    REF_SW = { isa = PBXFileReference; path = App.swift; sourceTree = "<group>"; };
    BF_M = { isa = PBXBuildFile; fileRef = REF_M; };
    BF_SW = { isa = PBXBuildFile; fileRef = REF_SW; };
    PROD_H = { isa = PBXFileReference; path = HostApp.app; sourceTree = BUILT_PRODUCTS_DIR; };
    PH_SRC = { isa = PBXSourcesBuildPhase; files = (BF_M, BF_SW); };
    H_TGT = {
      isa = PBXNativeTarget;
      name = HostApp;
      productName = HostApp;
      productReference = PROD_H;
      productType = "com.apple.product-type.application";
      buildConfigurationList = T_CFGS;
      buildPhases = (PH_SRC);
      packageProductDependencies = (DEP_WS_PKG);
    };
    H_CFGS = { isa = XCConfigurationList; buildConfigurations = (T_DBG); };
    T_CFGS = { isa = XCConfigurationList; buildConfigurations = (T_DBG); };
    T_DBG = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = {
        GENERATE_INFOPLIST_FILE = YES;
        PRODUCT_BUNDLE_IDENTIFIER = "com.example.wshost";
        IPHONEOS_DEPLOYMENT_TARGET = 17.0;
      };
    };
  };
}
''');

        final target = customHarness.simulatorTarget();
        final toolchain = customHarness.resolveSyncFixtureToolchain(target);
        final resources = SwiftBundleResources(
          fileSystem: customHarness.host.fileSystem,
          paths: ctx,
          log: customHarness.log,
        );
        final builder = XcodeProjectBuilder(
          runner: customHarness.runner,
          target: target,
          toolchain: toolchain,
          swiftPmBuilder: customHarness.createSwiftPmBuilder(target),
          compiler: NativeTargetCompiler(
            runner: customHarness.runner,
            toolchain: toolchain,
          ),
          resources: resources,
          infoPlist: SwiftInfoPlist(
            fileSystem: customHarness.host.fileSystem,
            paths: ctx,
            target: target,
            log: customHarness.log,
          ),
          assembler: SwiftBundleAssembler(
            target: target,
            resources: resources,
            log: customHarness.log,
          ),
        );

        await builder.build(
          SwiftProject(
            root: root,
            kind: SwiftProjectKind.xcodeWorkspace,
            containerPath: wsDir,
            iosDeploymentTarget: '17.0',
          ),
          options: const SwiftBuildOptions(),
        );

        final depsDir = ctx.join(
          target.intermediatesDirectory(root),
          'xcode-swiftpm-deps',
        );
        expect(
          File(ctx.join(depsDir, 'Package.resolved')).readAsStringSync(),
          wsResolvedContents,
        );
        expect(
          File(ctx.join(depsDir, 'Package.swift')).readAsStringSync(),
          contains('LocalKit'),
        );

        final clangCompile = customHarness.processHandler.invocations
            .firstWhere(
              (i) =>
                  ctx.basename(i.executable).startsWith('clang') &&
                  i.arguments.any((a) => a.endsWith('Bridge.m')),
            );
        expect(
          clangCompile.arguments,
          contains('-fmodule-map-file=$modMapPath'),
        );
      } finally {
        customHarness.dispose();
      }
    },
  );
}

Uint8List fatDynamicMachOFixture() {
  final slice = linkableMachODylib();
  const sliceOffset = 64;
  final out = Uint8List(sliceOffset + slice.length);
  ByteData.sublistView(out)
    ..setUint32(0, 0xCAFEBABE)
    ..setUint32(4, 1)
    ..setUint32(8, 0x0100000C)
    ..setUint32(12, 0)
    ..setUint32(16, sliceOffset)
    ..setUint32(20, slice.length)
    ..setUint32(24, 14);
  out.setRange(sliceOffset, sliceOffset + slice.length, slice);
  return out;
}

Uint8List fatArchiveFixture() {
  final archive = '!<arch>\nobjects'.codeUnits;
  const sliceOffset = 64;
  final out = Uint8List(sliceOffset + archive.length);
  ByteData.sublistView(out)
    ..setUint32(0, 0xCAFEBABE)
    ..setUint32(4, 1)
    ..setUint32(16, sliceOffset)
    ..setUint32(20, archive.length);
  out.setRange(sliceOffset, sliceOffset + archive.length, archive);
  return out;
}
