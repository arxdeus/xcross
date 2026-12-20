// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_parser.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';

import '../support/native_test_file_system.dart';

void main() {
  group('PbxProject extensions', () {
    test('classifies product types and exposes target lookup helpers', () {
      const pbxproj = r'''
// !$*UTF8*$!
{
  rootObject = ROOT;
  objects = {
    ROOT = { isa = PBXProject; targets = (APP, FWK, STATIC, DYLIB, BUNDLE, EXT, UTEST, UITEST, TOOL); };
    APP = { isa = PBXNativeTarget; name = MyApp; productName = MyApp; productType = "com.apple.product-type.application"; };
    FWK = { isa = PBXNativeTarget; name = CoreKit; productName = CoreKitProduct; productType = "com.apple.product-type.framework"; };
    STATIC = { isa = PBXNativeTarget; name = StaticLib; productType = "com.apple.product-type.library.static"; };
    DYLIB = { isa = PBXNativeTarget; name = DynLib; productType = "com.apple.product-type.library.dynamic"; };
    BUNDLE = { isa = PBXNativeTarget; name = AssetsBundle; productType = "com.apple.product-type.bundle"; };
    EXT = { isa = PBXNativeTarget; name = WidgetExt; productType = "com.apple.product-type.app-extension"; };
    UTEST = { isa = PBXNativeTarget; name = AppTests; productType = "com.apple.product-type.bundle.unit-test"; };
    UITEST = { isa = PBXNativeTarget; name = AppUITests; productType = "com.apple.product-type.bundle.ui-testing"; };
    TOOL = { isa = PBXNativeTarget; name = HelperTool; productType = "com.apple.product-type.tool"; };
    AGG = { isa = PBXAggregateTarget; name = PrepAll; };
  };
}
''';

      final project = PbxProject.parse(pbxproj, projectDirectory: '/repo');
      expect(project.allNativeTargets, hasLength(9));
      expect(project.targetById('APP')?.string('name'), 'MyApp');
      expect(project.targetById('AGG')?.isa, 'PBXAggregateTarget');
      expect(project.targetById('ROOT'), isNull);
      expect(project.targetByName('CoreKitProduct')?.id, 'FWK');
      expect(project.targetByName('PrepAll')?.id, 'AGG');

      expect(
        project.targetsOfType(PbxProductType.application).single.id,
        'APP',
      );
      expect(project.targetsOfType(PbxProductType.framework).single.id, 'FWK');
      expect(
        project.targetsOfType(PbxProductType.staticLibrary).single.id,
        'STATIC',
      );
      expect(
        project.targetsOfType(PbxProductType.dynamicLibrary).single.id,
        'DYLIB',
      );
      expect(project.targetsOfType(PbxProductType.bundle).single.id, 'BUNDLE');
      expect(
        project.targetsOfType(PbxProductType.appExtension).single.id,
        'EXT',
      );
      expect(project.targetsOfType(PbxProductType.unitTest).single.id, 'UTEST');
      expect(project.targetsOfType(PbxProductType.uiTest).single.id, 'UITEST');
      expect(project.targetsOfType(PbxProductType.other).single.id, 'TOOL');
    });

    test(
      'resolves local, proxy, and cross-project target dependency graphs',
      () {
        const pbxproj = r'''
// !$*UTF8*$!
{
  rootObject = ROOT;
  objects = {
    ROOT = { isa = PBXProject; targets = (APP, FEATURE, CORE, EXT); };
    APP = {
      isa = PBXNativeTarget;
      name = App;
      productType = "com.apple.product-type.application";
      dependencies = (DEP_FEATURE, DEP_EXT, DEP_CROSS);
    };
    FEATURE = {
      isa = PBXNativeTarget;
      name = Feature;
      productType = "com.apple.product-type.framework";
      dependencies = (DEP_CORE_VIA_PROXY);
    };
    EXT = {
      isa = PBXNativeTarget;
      name = ShareExt;
      productType = "com.apple.product-type.app-extension";
      dependencies = (DEP_CORE_DIRECT);
    };
    CORE = {
      isa = PBXNativeTarget;
      name = Core;
      productType = "com.apple.product-type.library.static";
    };
    DEP_FEATURE = { isa = PBXTargetDependency; target = FEATURE; };
    DEP_EXT = { isa = PBXTargetDependency; target = EXT; };
    DEP_CORE_DIRECT = { isa = PBXTargetDependency; target = CORE; };
    DEP_CORE_VIA_PROXY = { isa = PBXTargetDependency; targetProxy = PROXY_LOCAL; };
    PROXY_LOCAL = {
      isa = PBXContainerItemProxy;
      containerPortal = ROOT;
      proxyType = 1;
      remoteGlobalIDString = CORE;
      remoteInfo = Core;
    };
    DEP_CROSS = { isa = PBXTargetDependency; name = RemoteKit; targetProxy = PROXY_CROSS; };
    PROXY_CROSS = {
      isa = PBXContainerItemProxy;
      containerPortal = REMOTE_PROJ;
      proxyType = 1;
      remoteGlobalIDString = REMOTE_TARGET_ID;
      remoteInfo = RemoteKit;
    };
    REMOTE_PROJ = {
      isa = PBXFileReference;
      lastKnownFileType = "wrapper.pb-project";
      path = Packages/Remote/Remote.xcodeproj;
      sourceTree = SOURCE_ROOT;
    };
  };
}
''';

        final project = PbxProject.parse(pbxproj, projectDirectory: '/repo');
        final order = project.topologicalBuildOrder('APP');
        expect(order, ['CORE', 'FEATURE', 'EXT', 'APP']);

        final appDeps = project.targetDependencies('APP', paths: p.posix);
        final cross = appDeps.last;
        expect(cross.isCrossProject, isTrue);
        expect(cross.isLocal, isFalse);
        expect(
          cross.proxy?.containerProjectPath,
          '/repo/Packages/Remote/Remote.xcodeproj',
        );
        expect(cross.proxy?.remoteGlobalId, 'REMOTE_TARGET_ID');
        expect(cross.proxy?.remoteInfo, 'RemoteKit');
      },
    );

    test('detects dependency cycles and unknown root target ids', () {
      const pbxproj = r'''
// !$*UTF8*$!
{
  rootObject = ROOT;
  objects = {
    ROOT = { isa = PBXProject; targets = (A, B); };
    A = { isa = PBXNativeTarget; name = A; dependencies = (DA); };
    B = { isa = PBXNativeTarget; name = B; dependencies = (DB); };
    DA = { isa = PBXTargetDependency; target = B; };
    DB = { isa = PBXTargetDependency; target = A; };
  };
}
''';

      final project = PbxProject.parse(pbxproj, projectDirectory: '/repo');
      expect(() => project.topologicalBuildOrder('A'), throwsFormatException);
      expect(
        () => project.topologicalBuildOrder('MISSING'),
        throwsArgumentError,
      );
    });

    test('reads build phases for any target including sources, frameworks, '
        'resources, copyFiles, headers, and shellScripts', () {
      final tmp = Directory.systemTemp.createTempSync('pbx_phases_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final syncDir = Directory(p.join(tmp.path, 'KitSources'))..createSync();
      File(p.join(syncDir.path, 'Extra.swift')).writeAsStringSync('');
      File(p.join(syncDir.path, 'Ignored.swift')).writeAsStringSync('');
      File(p.join(syncDir.path, 'Banner.png')).writeAsStringSync('');

      const pbxproj = r'''
// !$*UTF8*$!
{
  rootObject = ROOT;
  objects = {
    ROOT = { isa = PBXProject; targets = (APP, KIT, EXT); };
    APP = {
      isa = PBXNativeTarget;
      name = MyApp;
      productType = "com.apple.product-type.application";
      buildPhases = (APP_SOURCES, APP_FRAMEWORKS, APP_RESOURCES, APP_EMBED_FWK, APP_EMBED_PLUGINS, APP_SCRIPT);
    };
    KIT = {
      isa = PBXNativeTarget;
      name = MyKit;
      productType = "com.apple.product-type.framework";
      productReference = KIT_PROD;
      buildPhases = (KIT_SOURCES, KIT_HEADERS);
      fileSystemSynchronizedGroups = (SYNC_GROUP);
    };
    EXT = {
      isa = PBXNativeTarget;
      name = MyExt;
      productType = "com.apple.product-type.app-extension";
      productReference = EXT_PROD;
    };
    SYNC_GROUP = {
      isa = PBXFileSystemSynchronizedRootGroup;
      path = KitSources;
      sourceTree = SOURCE_ROOT;
      exceptions = (SYNC_EXC);
    };
    SYNC_EXC = {
      isa = PBXFileSystemSynchronizedBuildFileExceptionSet;
      target = KIT;
      membershipExceptions = (Ignored.swift);
    };

    APP_SOURCES = { isa = PBXSourcesBuildPhase; files = (BF_APP_SWIFT); };
    KIT_SOURCES = { isa = PBXSourcesBuildPhase; files = (BF_KIT_OBJC); };
    APP_FRAMEWORKS = { isa = PBXFrameworksBuildPhase; files = (BF_UIKIT, BF_LIBZ, BF_KIT_LINK, BF_VENDOR_XC, BF_STATIC_A, BF_WEAK_FWK, BF_SPM, BF_CROSS); };
    APP_RESOURCES = { isa = PBXResourcesBuildPhase; files = (BF_VARIANT, BF_XCSTRINGS); };
    APP_EMBED_FWK = {
      isa = PBXCopyFilesBuildPhase;
      name = "Embed Frameworks";
      dstPath = "";
      dstSubfolderSpec = 10;
      files = (BF_EMBED_KIT);
    };
    APP_EMBED_PLUGINS = {
      isa = PBXCopyFilesBuildPhase;
      name = "Embed Foundation Extensions";
      dstPath = "";
      dstSubfolderSpec = 13;
      files = (BF_EMBED_EXT);
    };
    KIT_HEADERS = { isa = PBXHeadersBuildPhase; files = (BF_HDR_PUB, BF_HDR_PRIV, BF_HDR_PROJ); };
    APP_SCRIPT = {
      isa = PBXShellScriptBuildPhase;
      name = "Run Codegen";
      shellPath = /bin/zsh;
      shellScript = "echo codegen";
      inputPaths = ("$(SRCROOT)/input.txt");
      outputPaths = ("$(DERIVED_FILE_DIR)/out.swift");
      alwaysOutOfDate = 1;
    };

    BF_APP_SWIFT = { isa = PBXBuildFile; fileRef = REF_APP_SWIFT; };
    BF_KIT_OBJC = { isa = PBXBuildFile; fileRef = REF_KIT_OBJC; };
    BF_UIKIT = { isa = PBXBuildFile; fileRef = REF_UIKIT; };
    BF_LIBZ = { isa = PBXBuildFile; fileRef = REF_LIBZ; };
    BF_KIT_LINK = { isa = PBXBuildFile; fileRef = KIT_PROD; };
    BF_VENDOR_XC = { isa = PBXBuildFile; fileRef = REF_VENDOR_XC; };
    BF_STATIC_A = { isa = PBXBuildFile; fileRef = REF_STATIC_A; };
    BF_WEAK_FWK = { isa = PBXBuildFile; fileRef = REF_WEAK_FWK; settings = { ATTRIBUTES = (Weak, ); }; };
    BF_SPM = { isa = PBXBuildFile; productRef = SPM_DEP; };
    BF_CROSS = { isa = PBXBuildFile; fileRef = REF_PROXY; };
    BF_VARIANT = { isa = PBXBuildFile; fileRef = VARIANT_STRINGS; };
    BF_XCSTRINGS = { isa = PBXBuildFile; fileRef = REF_XCSTRINGS; };
    BF_EMBED_KIT = { isa = PBXBuildFile; fileRef = KIT_PROD; settings = { ATTRIBUTES = (CodeSignOnCopy, RemoveHeadersOnCopy); }; };
    BF_EMBED_EXT = { isa = PBXBuildFile; fileRef = EXT_PROD; settings = { ATTRIBUTES = (CodeSignOnCopy); }; };
    BF_HDR_PUB = { isa = PBXBuildFile; fileRef = REF_HDR_PUB; settings = { ATTRIBUTES = (Public); }; };
    BF_HDR_PRIV = { isa = PBXBuildFile; fileRef = REF_HDR_PRIV; settings = { ATTRIBUTES = (Private); }; };
    BF_HDR_PROJ = { isa = PBXBuildFile; fileRef = REF_HDR_PROJ; };

    REF_APP_SWIFT = { isa = PBXFileReference; path = App/App.swift; sourceTree = PROJECT_DIR; };
    REF_KIT_OBJC = { isa = PBXFileReference; path = Kit/Bridge.m; sourceTree = SOURCE_ROOT; };
    REF_UIKIT = { isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = UIKit.framework; path = System/Library/Frameworks/UIKit.framework; sourceTree = SDKROOT; };
    REF_LIBZ = { isa = PBXFileReference; lastKnownFileType = "sourcecode.text-based-dylib-definition"; name = libz.tbd; path = usr/lib/libz.tbd; sourceTree = SDKROOT; };
    KIT_PROD = { isa = PBXFileReference; explicitFileType = wrapper.framework; path = MyKit.framework; sourceTree = BUILT_PRODUCTS_DIR; };
    EXT_PROD = { isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; path = MyExt.appex; sourceTree = BUILT_PRODUCTS_DIR; };
    REF_VENDOR_XC = { isa = PBXFileReference; path = Vendor/Analytics.xcframework; sourceTree = SOURCE_ROOT; };
    REF_STATIC_A = { isa = PBXFileReference; path = Vendor/libcrypto.a; sourceTree = SOURCE_ROOT; };
    REF_WEAK_FWK = { isa = PBXFileReference; path = Vendor/Optional.framework; sourceTree = SOURCE_ROOT; };
    REF_XCSTRINGS = { isa = PBXFileReference; path = Resources/Localizable.xcstrings; sourceTree = SOURCE_ROOT; };
    VARIANT_STRINGS = { isa = PBXVariantGroup; path = InfoPlist.strings; children = (REF_EN_STRINGS, REF_FR_STRINGS); };
    REF_EN_STRINGS = { isa = PBXFileReference; path = en.lproj/InfoPlist.strings; sourceTree = "<group>"; };
    REF_FR_STRINGS = { isa = PBXFileReference; path = fr.lproj/InfoPlist.strings; sourceTree = "<group>"; };
    REF_HDR_PUB = { isa = PBXFileReference; path = Kit/Public.h; sourceTree = SOURCE_ROOT; };
    REF_HDR_PRIV = { isa = PBXFileReference; path = Kit/Private.h; sourceTree = SOURCE_ROOT; };
    REF_HDR_PROJ = { isa = PBXFileReference; path = Kit/Internal.h; sourceTree = SOURCE_ROOT; };
    SPM_DEP = { isa = PBXPackageProductDependency; productName = IgnoredBadIsa; };
    SPM_DEP_REAL = { isa = XCSwiftPackageProductDependency; productName = Alamofire; };
    REF_PROXY = { isa = PBXReferenceProxy; path = SubKit.framework; remoteRef = CROSS_PROXY; sourceTree = BUILT_PRODUCTS_DIR; };
    CROSS_PROXY = { isa = PBXContainerItemProxy; containerPortal = SUB_PROJ; proxyType = 2; remoteGlobalIDString = SUB_KIT_PROD; remoteInfo = SubKit; };
    SUB_PROJ = { isa = PBXFileReference; path = Sub/Sub.xcodeproj; sourceTree = SOURCE_ROOT; };
  };
}
''';

      final project = PbxProject.parse(
        pbxproj.replaceFirst(
          'BF_SPM = { isa = PBXBuildFile; productRef = SPM_DEP; };',
          'BF_SPM = { isa = PBXBuildFile; productRef = SPM_DEP_REAL; };',
        ),
        projectDirectory: tmp.path,
      );
      const fs = NativeTestFileSystem();

      expect(project.sourcesForTarget('KIT', fileSystem: fs), [
        p.normalize(p.join(tmp.path, 'Kit', 'Bridge.m')),
        p.normalize(p.join(tmp.path, 'KitSources', 'Extra.swift')),
      ]);
      expect(project.resourcesForTarget('KIT', fileSystem: fs), [
        p.normalize(p.join(tmp.path, 'KitSources', 'Banner.png')),
      ]);
      expect(project.resourcesForTarget('APP'), [
        p.normalize(p.join(tmp.path, 'en.lproj', 'InfoPlist.strings')),
        p.normalize(p.join(tmp.path, 'fr.lproj', 'InfoPlist.strings')),
        p.normalize(p.join(tmp.path, 'Resources', 'Localizable.xcstrings')),
      ]);

      final frameworks = project.frameworksForTarget(
        'APP',
        sdkRoot: '/sdks/iPhoneOS.sdk',
        builtProductsDir: '/build/Debug-iphoneos',
        paths: p.posix,
      );
      expect(frameworks.map((f) => (f.kind, f.linkName, f.isWeak)), [
        (PbxFrameworkKind.systemFramework, 'UIKit', false),
        (PbxFrameworkKind.systemLibrary, 'z', false),
        (PbxFrameworkKind.projectTarget, 'MyKit', false),
        (PbxFrameworkKind.xcframework, 'Analytics', false),
        (PbxFrameworkKind.staticLibrary, 'crypto', false),
        (PbxFrameworkKind.framework, 'Optional', true),
        (PbxFrameworkKind.swiftPackageProduct, 'Alamofire', false),
        (PbxFrameworkKind.crossProjectTarget, 'SubKit', false),
      ]);
      expect(
        frameworks[0].resolvedPath,
        '/sdks/iPhoneOS.sdk/System/Library/Frameworks/UIKit.framework',
      );
      expect(
        frameworks[2].resolvedPath,
        '/build/Debug-iphoneos/MyKit.framework',
      );
      expect(frameworks[2].linkedTargetId, 'KIT');
      expect(
        frameworks[7].crossProjectProxy?.containerProjectPath,
        p.posix.normalize(p.posix.join(tmp.path, 'Sub', 'Sub.xcodeproj')),
      );

      final copyPhases = project.copyFilesPhasesForTarget(
        'APP',
        builtProductsDir: '/build/Debug-iphoneos',
        paths: p.posix,
      );
      expect(copyPhases, hasLength(2));
      expect(copyPhases[0].destination, PbxCopyDestination.frameworks);
      expect(copyPhases[0].files.single.codeSignOnCopy, isTrue);
      expect(copyPhases[0].files.single.removeHeadersOnCopy, isTrue);
      expect(copyPhases[0].files.single.linkedTargetId, 'KIT');
      expect(copyPhases[1].destination, PbxCopyDestination.plugIns);
      expect(copyPhases[1].files.single.linkedTargetId, 'EXT');

      final headers = project.headersForTarget('KIT');
      expect(headers.map((h) => h.role), [
        PbxHeaderRole.public,
        PbxHeaderRole.private,
        PbxHeaderRole.project,
      ]);

      final scripts = project.shellScriptPhasesForTarget('APP');
      expect(scripts, hasLength(1));
      expect(scripts.single.name, 'Run Codegen');
      expect(scripts.single.shellPath, '/bin/zsh');
      expect(scripts.single.shellScript, 'echo codegen');
      expect(scripts.single.alwaysOutOfDate, isTrue);
      expect(scripts.single.inputPaths, [r'$(SRCROOT)/input.txt']);
      expect(scripts.single.outputPaths, [r'$(DERIVED_FILE_DIR)/out.swift']);
    });

    test('reads SwiftPM remote/local package refs and target product deps', () {
      const pbxproj = r'''
// !$*UTF8*$!
{
  rootObject = ROOT;
  objects = {
    ROOT = {
      isa = PBXProject;
      packageReferences = (REMOTE_1, LOCAL_1);
      targets = (APP);
    };
    APP = {
      isa = PBXNativeTarget;
      name = MyApp;
      packageProductDependencies = (DEP_1, DEP_2, DEP_PLUGIN);
    };
    REMOTE_1 = {
      isa = XCRemoteSwiftPackageReference;
      repositoryURL = "https://github.com/Alamofire/Alamofire.git";
      requirement = {
        kind = upToNextMajorVersion;
        minimumVersion = 5.9.0;
      };
    };
    LOCAL_1 = {
      isa = XCLocalSwiftPackageReference;
      relativePath = "../Packages/SharedUI";
    };
    DEP_1 = {
      isa = XCSwiftPackageProductDependency;
      package = REMOTE_1;
      productName = Alamofire;
    };
    DEP_2 = {
      isa = XCSwiftPackageProductDependency;
      package = LOCAL_1;
      productName = SharedUI;
    };
    DEP_PLUGIN = {
      isa = XCSwiftPackageProductDependency;
      package = REMOTE_1;
      productName = "plugin:SwiftLintBuildToolPlugin";
    };
  };
}
''';

      final project = PbxProject.parse(pbxproj, projectDirectory: '/repo/App');

      expect(project.remoteSwiftPackages, hasLength(1));
      expect(
        project.remoteSwiftPackages.single.repositoryUrl,
        'https://github.com/Alamofire/Alamofire.git',
      );
      expect(
        project.remoteSwiftPackages.single.requirementKind,
        'upToNextMajorVersion',
      );

      final locals = project.localSwiftPackagesWith(paths: p.posix);
      expect(locals, hasLength(1));
      expect(locals.single.relativePath, '../Packages/SharedUI');
      expect(locals.single.resolvedPath, '/repo/Packages/SharedUI');

      final deps = project.swiftPackageProductDependencies(
        'APP',
        paths: p.posix,
      );
      expect(deps.map((d) => (d.productName, d.isPlugin)), [
        ('Alamofire', false),
        ('SharedUI', false),
        ('plugin:SwiftLintBuildToolPlugin', true),
      ]);
      expect(deps[0].remotePackage?.repositoryUrl, contains('Alamofire'));
      expect(deps[1].localPackage?.resolvedPath, '/repo/Packages/SharedUI');
    });

    test('local Swift package with an absolute relativePath', () {
      // XcodeGen writes the path as given, so a package named by absolute
      // path (`packages: Kit: path: /abs/Kit`) gets an absolute relativePath.
      const pbxproj = r'''
// !$*UTF8*$!
{
  rootObject = ROOT;
  objects = {
    ROOT = {
      isa = PBXProject;
      targets = (APP);
      packageReferences = (LOCAL_1);
    };
    APP = {
      isa = PBXNativeTarget;
      name = MyApp;
      packageProductDependencies = (DEP_1);
    };
    LOCAL_1 = {
      isa = XCLocalSwiftPackageReference;
      relativePath = "/opt/vendor/Kit";
    };
    DEP_1 = {
      isa = XCSwiftPackageProductDependency;
      package = LOCAL_1;
      productName = Kit;
    };
  };
}
''';

      final project = PbxProject.parse(pbxproj, projectDirectory: '/repo/App');

      final locals = project.localSwiftPackagesWith(paths: p.posix);
      expect(locals.single.relativePath, '/opt/vendor/Kit');
      expect(locals.single.resolvedPath, '/opt/vendor/Kit');
      final deps = project.swiftPackageProductDependencies(
        'APP',
        paths: p.posix,
      );
      expect(deps.single.localPackage?.resolvedPath, '/opt/vendor/Kit');
    });

    test(
      'resolveFileReference supports SDKROOT, BUILT_PRODUCTS_DIR, SOURCE_ROOT, '
      'and PROJECT_DIR without breaking omitted-arg behavior',
      () {
        const pbxproj = r'''
// !$*UTF8*$!
{
  rootObject = ROOT;
  objects = {
    ROOT = { isa = PBXProject; };
    SDK_REF = { isa = PBXFileReference; path = System/Library/Frameworks/UIKit.framework; sourceTree = SDKROOT; };
    PROD_REF = { isa = PBXFileReference; path = MyApp.app; sourceTree = BUILT_PRODUCTS_DIR; };
    SRC_REF = { isa = PBXFileReference; path = Sources/App.swift; sourceTree = SOURCE_ROOT; };
    PROJ_REF = { isa = PBXFileReference; path = Config/Info.plist; sourceTree = PROJECT_DIR; };
    ABS_GROUP = { isa = PBXGroup; path = /opt/external; sourceTree = "<absolute>"; children = (ABS_CHILD); };
    ABS_CHILD = { isa = PBXFileReference; path = lib/Foo.a; sourceTree = "<group>"; };
  };
}
''';

        final project = PbxProject.parse(
          pbxproj,
          projectDirectory: '/repo/ios',
        );
        expect(project.resolveFileReference('SDK_REF'), isNull);
        expect(project.resolveFileReference('PROD_REF'), isNull);
        expect(
          project.resolveFileReference(
            'SDK_REF',
            sdkRoot: '/sdks/iPhoneOS.sdk',
            paths: p.posix,
          ),
          '/sdks/iPhoneOS.sdk/System/Library/Frameworks/UIKit.framework',
        );
        expect(
          project.resolveFileReference(
            'PROD_REF',
            builtProductsDir: '/build/Release-iphoneos',
            paths: p.posix,
          ),
          '/build/Release-iphoneos/MyApp.app',
        );
        expect(
          project.resolveFileReference('SRC_REF', paths: p.posix),
          '/repo/ios/Sources/App.swift',
        );
        expect(
          project.resolveFileReference('PROJ_REF', paths: p.posix),
          '/repo/ios/Config/Info.plist',
        );
        expect(
          project.resolveFileReference('ABS_CHILD', paths: p.posix),
          '/opt/external/lib/Foo.a',
        );
      },
    );

    test(
      'evaluates conditional build settings and extracts GENERATE_INFOPLIST_FILE '
      'and INFOPLIST_KEY_* entries',
      () {
        const pbxproj = r'''
// !$*UTF8*$!
{
  rootObject = ROOT;
  objects = {
    ROOT = { isa = PBXProject; buildConfigurationList = PLIST; targets = (APP); };
    PLIST = { isa = XCConfigurationList; buildConfigurations = (PDEBUG, PRELEASE); };
    PDEBUG = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = {
        "CODE_SIGN_IDENTITY[sdk=iphoneos*]" = "Apple Development";
        "CODE_SIGN_IDENTITY[sdk=iphonesimulator*]" = "-";
        "OTHER_SWIFT_FLAGS[config=Debug]" = "-DDEBUG_CFG";
        "OTHER_SWIFT_FLAGS[config=Release]" = "-DRELEASE_CFG";
      };
    };
    PRELEASE = {
      isa = XCBuildConfiguration;
      name = Release;
      buildSettings = {
        "OTHER_SWIFT_FLAGS[config=Release]" = "-DRELEASE_CFG";
      };
    };
    APP = {
      isa = PBXNativeTarget;
      name = MyApp;
      productType = "com.apple.product-type.application";
      buildConfigurationList = TLIST;
    };
    TLIST = { isa = XCConfigurationList; buildConfigurations = (TDEBUG, TRELEASE); };
    TDEBUG = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = {
        PRODUCT_NAME = DemoApp;
        GENERATE_INFOPLIST_FILE = YES;
        "PRODUCT_BUNDLE_IDENTIFIER" = "com.example.base";
        "PRODUCT_BUNDLE_IDENTIFIER[sdk=iphone*]" = "com.example.iphone";
        "PRODUCT_BUNDLE_IDENTIFIER[sdk=iphonesimulator*]" = "com.example.sim";
        "INFOPLIST_KEY_CFBundleDisplayName" = "$(PRODUCT_NAME)";
        "INFOPLIST_KEY_UIApplicationSceneManifest_Generation" = YES;
        "INFOPLIST_KEY_UILaunchScreen_Generation" = YES;
        "INFOPLIST_KEY_ITSAppUsesNonExemptEncryption" = NO;
        "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone" = "UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft";
        "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad" = "UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown";
        "OTHER_SWIFT_FLAGS[sdk=iphoneos*]" = "$(inherited) -DDEVICE";
      };
    };
    TRELEASE = {
      isa = XCBuildConfiguration;
      name = Release;
      buildSettings = {
        GENERATE_INFOPLIST_FILE = NO;
      };
    };
  };
}
''';

        final project = PbxProject.parse(pbxproj, projectDirectory: '/repo');
        final app = project.targetById('APP')!;

        expect(
          project.buildSetting(app, 'CODE_SIGN_IDENTITY', sdk: 'iphoneos26.5'),
          'Apple Development',
        );
        expect(
          project.buildSetting(
            app,
            'CODE_SIGN_IDENTITY',
            sdk: 'iphonesimulator26.5',
          ),
          '-',
        );
        expect(
          project.buildSetting(
            app,
            'PRODUCT_BUNDLE_IDENTIFIER',
            sdk: 'iphoneos',
          ),
          'com.example.iphone',
        );
        expect(
          project.buildSetting(
            app,
            'PRODUCT_BUNDLE_IDENTIFIER',
            sdk: 'iphonesimulator',
          ),
          'com.example.sim',
        );
        expect(
          project.buildSetting(app, 'OTHER_SWIFT_FLAGS', sdk: 'iphoneos'),
          '-DDEBUG_CFG -DDEVICE',
        );
        expect(
          project.buildSetting(
            app,
            'OTHER_SWIFT_FLAGS',
            configuration: 'Release',
          ),
          '-DRELEASE_CFG',
        );

        expect(project.generatesInfoPlist(app), isTrue);
        expect(
          project.generatesInfoPlist(app, configuration: 'Release'),
          isFalse,
        );

        final rawKeys = project.infoPlistKeySettings(app);
        expect(rawKeys['CFBundleDisplayName'], 'DemoApp');
        expect(rawKeys['UILaunchScreen_Generation'], 'YES');

        final plistEntries = project.infoPlistEntries(app);
        expect(plistEntries['CFBundleDisplayName'], 'DemoApp');
        expect(plistEntries['ITSAppUsesNonExemptEncryption'], isFalse);
        expect(plistEntries['UILaunchScreen'], <String, Object?>{});
        expect(plistEntries['UIApplicationSceneManifest'], {
          'UIApplicationSupportsMultipleScenes': false,
        });
        expect(plistEntries['UISupportedInterfaceOrientations'], [
          'UIInterfaceOrientationPortrait',
          'UIInterfaceOrientationLandscapeLeft',
        ]);
        expect(plistEntries['UISupportedInterfaceOrientations~ipad'], [
          'UIInterfaceOrientationPortrait',
          'UIInterfaceOrientationPortraitUpsideDown',
        ]);
      },
    );

    test(
      'P1-4: isTargetSource and isTargetResource normalize extension case and '
      'cover .cc/.cxx/.hh/.hxx/.pch',
      () {
        for (final source in [
          'main.swift',
          'Main.SWIFT',
          'bridge.M',
          'bridge.MM',
          'helper.C',
          'engine.CPP',
          'engine.cc',
          'engine.CC',
          'engine.cxx',
          'engine.CXX',
        ]) {
          expect(PbxProject.isTargetSource(source), isTrue, reason: source);
          expect(PbxProject.isTargetResource(source), isFalse, reason: source);
        }

        for (final nonResource in [
          'Header.h',
          'Header.HH',
          'Header.hpp',
          'Header.hxx',
          'Prefix.pch',
          'Prefix.PCH',
          'App.ENTITLEMENTS',
          'module.modulemap',
          'Debug.xcconfig',
          'README.MD',
          'Module.swiftinterface',
        ]) {
          expect(
            PbxProject.isTargetSource(nonResource),
            isFalse,
            reason: nonResource,
          );
          expect(
            PbxProject.isTargetResource(nonResource),
            isFalse,
            reason: nonResource,
          );
        }

        for (final resource in [
          'Banner.PNG',
          'Data.JSON',
          'Localizable.xcstrings',
        ]) {
          expect(
            PbxProject.isTargetSource(resource),
            isFalse,
            reason: resource,
          );
          expect(
            PbxProject.isTargetResource(resource),
            isTrue,
            reason: resource,
          );
        }
      },
    );

    test(
      'P1-5: synchronizedFiles excludes directory-prefix membershipExceptions '
      'and treats .xcframework/.xcdatamodel/.mlpackage as bundle directories',
      () {
        final tmp = Directory.systemTemp.createTempSync('pbx_sync_dirs_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final root = Directory(p.join(tmp.path, 'AppSources'))..createSync();
        File(p.join(root.path, 'App.swift')).writeAsStringSync('');
        File(p.join(root.path, 'Native.CXX')).writeAsStringSync('');
        File(p.join(root.path, 'Private.hh')).writeAsStringSync('');
        File(p.join(root.path, 'Prefix.pch')).writeAsStringSync('');

        final previewDir = Directory(p.join(root.path, 'Preview Content'))
          ..createSync();
        File(p.join(previewDir.path, 'Foo.swift')).writeAsStringSync('');
        final previewNested = Directory(p.join(previewDir.path, 'Nested'))
          ..createSync();
        File(p.join(previewNested.path, 'Mock.json')).writeAsStringSync('');

        // Sibling directory sharing a prefix must not be excluded.
        final previewExtra = Directory(
          p.join(root.path, 'Preview ContentExtra'),
        )..createSync();
        File(p.join(previewExtra.path, 'Keep.swift')).writeAsStringSync('');

        final xcframework = Directory(p.join(root.path, 'Vendor.xcframework'))
          ..createSync();
        File(p.join(xcframework.path, 'Info.plist')).writeAsStringSync('');
        final xcdatamodel = Directory(p.join(root.path, 'Model.xcdatamodel'))
          ..createSync();
        File(p.join(xcdatamodel.path, 'contents')).writeAsStringSync('');
        final mlpackage = Directory(p.join(root.path, 'Classifier.mlpackage'))
          ..createSync();
        File(p.join(mlpackage.path, 'Manifest.json')).writeAsStringSync('');

        const pbxproj = r'''
// !$*UTF8*$!
{
  rootObject = ROOT;
  objects = {
    ROOT = { isa = PBXProject; targets = (APP, SIBLING); };
    APP = {
      isa = PBXNativeTarget;
      name = MyApp;
      productType = "com.apple.product-type.application";
      fileSystemSynchronizedGroups = (SYNC_GROUP);
    };
    SIBLING = {
      isa = PBXNativeTarget;
      name = Sibling;
      productType = "com.apple.product-type.framework";
      fileSystemSynchronizedGroups = (SYNC_GROUP);
    };
    SYNC_GROUP = {
      isa = PBXFileSystemSynchronizedRootGroup;
      path = AppSources;
      sourceTree = SOURCE_ROOT;
      exceptions = (EXC_APP, EXC_SIBLING);
    };
    EXC_APP = {
      isa = PBXFileSystemSynchronizedBuildFileExceptionSet;
      target = APP;
      membershipExceptions = ("Preview Content");
    };
    EXC_SIBLING = {
      isa = PBXFileSystemSynchronizedBuildFileExceptionSet;
      target = SIBLING;
      membershipExceptions = ("App.swift");
    };
  };
}
''';

        final project = PbxProject.parse(pbxproj, projectDirectory: tmp.path);
        const fs = NativeTestFileSystem();

        expect(project.sourcesForTarget('APP', fileSystem: fs), [
          p.normalize(p.join(root.path, 'App.swift')),
          p.normalize(p.join(root.path, 'Native.CXX')),
          p.normalize(p.join(previewExtra.path, 'Keep.swift')),
        ]);
        expect(project.resourcesForTarget('APP', fileSystem: fs), [
          p.normalize(p.join(root.path, 'Classifier.mlpackage')),
          p.normalize(p.join(root.path, 'Model.xcdatamodel')),
          p.normalize(p.join(root.path, 'Vendor.xcframework')),
        ]);
      },
    );

    test(
      'P1-6: _evaluateConditionalSettings expands same-config inherited against '
      'unconditional baseKey regardless of entry order',
      () {
        const pbxproj = r'''
// !$*UTF8*$!
{
  rootObject = ROOT;
  objects = {
    ROOT = { isa = PBXProject; buildConfigurationList = PLIST; targets = (APP); };
    PLIST = { isa = XCConfigurationList; buildConfigurations = (PDEBUG); };
    PDEBUG = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = {
        OTHER_LDFLAGS = "-ObjC";
        "OTHER_LDFLAGS[sdk=iphoneos*]" = "$(inherited) -lproj";
        OTHER_CFLAGS = "-DPROJ_BASE";
      };
    };
    APP = {
      isa = PBXNativeTarget;
      name = MyApp;
      productType = "com.apple.product-type.application";
      buildConfigurationList = TLIST;
    };
    TLIST = { isa = XCConfigurationList; buildConfigurations = (TDEBUG); };
    TDEBUG = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = {
        "OTHER_LDFLAGS[sdk=iphoneos*]" = "$(inherited) -lfoo";
        OTHER_LDFLAGS = "$(inherited) -ltarget";
        HEADER_SEARCH_PATHS = ("/base/inc");
        "HEADER_SEARCH_PATHS[sdk=iphoneos*]" = ("${inherited}", "/ios/inc");
        "OTHER_CFLAGS[sdk=iphoneos*]" = "${inherited} -DTARGET_IOS";
        "BRACED_SAME[sdk=iphoneos*]" = "${inherited} -lsame";
        BRACED_SAME = "-lbase";
      };
    };
  };
}
''';

        final project = PbxProject.parse(pbxproj, projectDirectory: '/repo');
        final app = project.targetById('APP')!;
        final settings = project.buildSettings(app, sdk: 'iphoneos26.5');

        // Project unconditional -> project conditional -> target unconditional -> target conditional.
        expect(settings['OTHER_LDFLAGS'], '-ObjC -lproj -ltarget -lfoo');
        // Target conditional only inherits from project unconditional.
        expect(settings['OTHER_CFLAGS'], '-DPROJ_BASE -DTARGET_IOS');
        // Same-config ${inherited} list and scalar regardless of key order.
        expect(settings['HEADER_SEARCH_PATHS'], ['/base/inc', '/ios/inc']);
        expect(settings['BRACED_SAME'], '-lbase -lsame');
      },
    );

    test(
      'P2-12: forwards paths, handles SRCROOT/DEVELOPER_DIR/PBXVariantGroup.path, '
      r'maps copy specs 18/20, exposes crossProjectProxy, and decodes \Uxxxx',
      () {
        const pbxproj = r'''
// !$*UTF8*$!
{
  rootObject = ROOT;
  objects = {
    ROOT = { isa = PBXProject; buildConfigurationList = PLIST; targets = (APP); };
    PLIST = { isa = XCConfigurationList; buildConfigurations = (PDEBUG); };
    PDEBUG = {
      isa = XCBuildConfiguration;
      name = Debug;
      baseConfigurationReference = PROJ_CFG;
      buildSettings = { PRODUCT_NAME = "Caf\U00e9 \UD83D\UDE00 \\Users"; };
    };
    APP = {
      isa = PBXNativeTarget;
      name = MyApp;
      productType = "com.apple.product-type.application";
      buildConfigurationList = TLIST;
      buildPhases = (RES_PHASE, COPY_EXT, COPY_XPC);
    };
    TLIST = { isa = XCConfigurationList; buildConfigurations = (TDEBUG); };
    TDEBUG = {
      isa = XCBuildConfiguration;
      name = Debug;
      baseConfigurationReference = TARGET_CFG;
      buildSettings = {};
    };
    PROJ_CFG = { isa = PBXFileReference; path = Config/Project.xcconfig; sourceTree = SRCROOT; };
    TARGET_CFG = { isa = PBXFileReference; path = Config/Target.xcconfig; sourceTree = SOURCE_ROOT; };
    DEV_REF = { isa = PBXFileReference; path = Platforms/iPhoneOS.platform/Developer/SDKs; sourceTree = DEVELOPER_DIR; };
    VARIANT_DIR = {
      isa = PBXVariantGroup;
      path = Localization;
      sourceTree = SOURCE_ROOT;
      children = (VARIANT_EN);
    };
    VARIANT_EN = { isa = PBXFileReference; path = en.lproj/Localizable.strings; sourceTree = "<group>"; };
    VARIANT_FILE_NAMED = {
      isa = PBXVariantGroup;
      path = Nested/Messages.strings;
      sourceTree = SOURCE_ROOT;
      children = (VARIANT_MSG_EN);
    };
    VARIANT_MSG_EN = { isa = PBXFileReference; path = en.lproj/Messages.strings; sourceTree = "<group>"; };
    RES_PHASE = { isa = PBXResourcesBuildPhase; files = (BF_VAR_DIR, BF_VAR_NAMED); };
    BF_VAR_DIR = { isa = PBXBuildFile; fileRef = VARIANT_DIR; };
    BF_VAR_NAMED = { isa = PBXBuildFile; fileRef = VARIANT_FILE_NAMED; };

    COPY_EXT = {
      isa = PBXCopyFilesBuildPhase;
      name = "Embed App Extensions";
      dstPath = "";
      dstSubfolderSpec = 20;
      files = (BF_EXT_PROXY);
    };
    COPY_XPC = {
      isa = PBXCopyFilesBuildPhase;
      name = "Embed XPC Services";
      dstPath = "";
      dstSubfolderSpec = 18;
      files = (BF_XPC);
    };
    BF_EXT_PROXY = { isa = PBXBuildFile; fileRef = EXT_PROXY_REF; settings = { ATTRIBUTES = (CodeSignOnCopy); }; };
    BF_XPC = { isa = PBXBuildFile; fileRef = XPC_REF; };
    EXT_PROXY_REF = { isa = PBXReferenceProxy; path = Widget.appex; remoteRef = EXT_ITEM_PROXY; sourceTree = BUILT_PRODUCTS_DIR; };
    EXT_ITEM_PROXY = {
      isa = PBXContainerItemProxy;
      containerPortal = EXT_PROJ;
      proxyType = 2;
      remoteGlobalIDString = EXT_TARGET_ID;
      remoteInfo = Widget;
    };
    EXT_PROJ = { isa = PBXFileReference; path = Extensions/Widget.xcodeproj; sourceTree = SRCROOT; };
    XPC_REF = { isa = PBXFileReference; path = Helper.xpc; sourceTree = BUILT_PRODUCTS_DIR; };
  };
}
''';

        final parsed = PbxParser(
          r'{ escaped = "Caf\U00e9\U2019s \UD83D\UDE00"; win = "\Users"; raw = "\\U00e9"; }',
        ).parseArchive();
        expect(parsed['escaped'], 'Café’s 😀');
        expect(parsed['win'], 'Users');
        expect(parsed['raw'], r'\U00e9');

        final project = PbxProject.parse(
          pbxproj,
          projectDirectory: r'C:\repo\ios',
        );
        final app = project.targetById('APP')!;
        expect(project.buildSetting(app, 'PRODUCT_NAME'), r'Café 😀 \Users');

        expect(project.baseConfigurationPaths(app, paths: p.windows), [
          r'C:\repo\ios\Config\Project.xcconfig',
          r'C:\repo\ios\Config\Target.xcconfig',
        ]);
        final layers = project.configurationLayers(app, paths: p.windows);
        expect(layers.map((l) => l.xcconfig).toList(), [
          r'C:\repo\ios\Config\Project.xcconfig',
          r'C:\repo\ios\Config\Target.xcconfig',
        ]);

        expect(
          project.resolveFileReference('PROJ_CFG', paths: p.windows),
          r'C:\repo\ios\Config\Project.xcconfig',
        );
        expect(project.resolveFileReference('DEV_REF'), isNull);
        expect(
          project.resolveFileReference(
            'DEV_REF',
            developerDir: '/Applications/Xcode.app/Contents/Developer',
            paths: p.posix,
          ),
          '/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs',
        );

        expect(project.resourcesForTarget('APP', paths: p.windows), [
          r'C:\repo\ios\Localization\en.lproj\Localizable.strings',
          r'C:\repo\ios\Nested\en.lproj\Messages.strings',
        ]);

        final copyPhases = project.copyFilesPhasesForTarget(
          'APP',
          builtProductsDir: r'C:\build\Debug-iphoneos',
          paths: p.windows,
        );
        expect(copyPhases, hasLength(2));
        expect(copyPhases[0].dstSubfolderSpec, 20);
        expect(copyPhases[0].destination, PbxCopyDestination.plugIns);
        expect(copyPhases[0].files.single.codeSignOnCopy, isTrue);
        expect(
          copyPhases[0].files.single.resolvedPath,
          r'C:\build\Debug-iphoneos\Widget.appex',
        );
        expect(
          copyPhases[0].files.single.crossProjectProxy?.containerProjectPath,
          r'C:\repo\ios\Extensions\Widget.xcodeproj',
        );
        expect(
          copyPhases[0].files.single.crossProjectProxy?.remoteGlobalId,
          'EXT_TARGET_ID',
        );
        expect(copyPhases[1].dstSubfolderSpec, 18);
        expect(copyPhases[1].destination, PbxCopyDestination.other);
      },
    );
  });
}
