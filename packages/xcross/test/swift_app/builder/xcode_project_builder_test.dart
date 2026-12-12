// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/swift_app/builder/native_target_compiler.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_assembler.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_resources.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_info_plist.dart';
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
      swiftPmBuilder: harness.createSwiftPmBuilder(target),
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
    'builds standalone .xcodeproj without xtool.yml: multi-target topological deps, xcconfig [sdk=], synchronized folder, xcframework, appex, and simulator AdHocSigner',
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

      // Verify binary Info.plist carries GENERATE_INFOPLIST_FILE display name.
      final appPlistBytes = File(
        ctx.join(result.outputPath, 'Info.plist'),
      ).readAsBytesSync();
      final appPlist =
          PropertyListSerialization.propertyListWithData(
                ByteData.sublistView(appPlistBytes),
              )
              as Map<Object?, Object?>;
      expect(appPlist['CFBundleDisplayName'], 'Native App');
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
      expect(
        File(
          ctx.join(result.outputPath, 'Frameworks', 'libXcrossXcodeDeps.dylib'),
        ).existsSync(),
        isFalse,
      );
      expect(
        File(
          ctx.join(
            result.outputPath,
            'Frameworks',
            'XcrossXcodeDeps.framework',
            'XcrossXcodeDeps',
          ),
        ).existsSync(),
        isTrue,
      );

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

      final wrapperManifest = File(
        ctx.join(
          harness.iphoneTarget().intermediatesDirectory(root),
          'xcode-swiftpm-deps',
          'Package.swift',
        ),
      ).readAsStringSync();
      expect(wrapperManifest, contains('platforms: [.iOS("17.0")]'));
      expect(wrapperManifest, isNot(contains('.iOS(.v')));
      expect(wrapperManifest, contains('https://example.com/SnapKit.git'));
      expect(wrapperManifest, contains('LocalKit'));
    },
  );
}
