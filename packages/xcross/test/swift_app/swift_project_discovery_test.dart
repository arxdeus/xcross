// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:cli_kit/composition/native_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/build_settings/xcconfig.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_discovery.dart';

void main() {
  late Directory root;
  late p.Context paths;
  late SwiftProjectDiscovery discovery;

  setUp(() {
    root = Directory.systemTemp.createTempSync('swift-discovery-test-');
    final host = detectPlatformHost();
    paths = host.paths.context;
    discovery = SwiftProjectDiscovery(host.fileSystem, paths);
  });

  tearDown(() => root.deleteSync(recursive: true));

  void writeFile(String rel, String content) {
    final file = File(p.join(root.path, rel));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
  }

  void makeDir(String rel) {
    Directory(p.join(root.path, rel)).createSync(recursive: true);
  }

  test(
    'CLI --project overrides xcross_project.yaml swift.project and other containers',
    () {
      writeFile('Package.swift', '''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "PkgApp",
    platforms: [.iOS(.v17)],
    products: [.library(name: "PkgApp", targets: ["PkgApp"])],
    targets: [.target(name: "PkgApp")]
)
''');
      makeDir('First.xcodeproj');
      makeDir('App.xcworkspace');
      makeDir('Custom/Other.xcodeproj');
      writeFile('xcross_project.yaml', '''
swift:
  org_id: com.example
  product: PkgApp
  project: Custom/Other.xcodeproj
''');

      final cliProject = discovery.discover(
        root.path,
        options: const SwiftBuildOptions(projectPath: 'Package.swift'),
      );
      expect(cliProject.kind, SwiftProjectKind.swiftPackage);
      expect(cliProject.containerPath, p.join(root.path, 'Package.swift'));
      expect(cliProject.bundleId, 'com.example.PkgApp');
    },
  );

  test(
    'precedence order: CLI > xcross_project.yaml > xcworkspace > xcodeproj > Package.swift',
    () {
      writeFile('Package.swift', '''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "PkgApp",
    platforms: [.iOS(.v17)],
    products: [.library(name: "PkgApp", targets: ["PkgApp"])],
    targets: [.target(name: "PkgApp")]
)
''');

      // Level 5: Package.swift only.
      var project = discovery.discover(root.path);
      expect(project.kind, SwiftProjectKind.swiftPackage);
      expect(project.containerPath, p.join(root.path, 'Package.swift'));
      expect(project.product, 'PkgApp');
      expect(project.iosDeploymentTarget, '17.0');

      // Level 4: Single .xcodeproj beats Package.swift.
      makeDir('Solo.xcodeproj');
      project = discovery.discover(root.path);
      expect(project.kind, SwiftProjectKind.xcodeProject);
      expect(project.containerPath, p.join(root.path, 'Solo.xcodeproj'));

      // Level 3: Single .xcworkspace beats single .xcodeproj and Package.swift.
      makeDir('Main.xcworkspace');
      project = discovery.discover(root.path);
      expect(project.kind, SwiftProjectKind.xcodeWorkspace);
      expect(project.containerPath, p.join(root.path, 'Main.xcworkspace'));

      // Level 2: xcross_project.yaml `swift.project` beats single .xcworkspace.
      makeDir('Nested/Target.xcodeproj');
      writeFile('xcross_project.yaml', '''
swift:
  project: Nested/Target.xcodeproj
  scheme: NestedScheme
''');
      project = discovery.discover(root.path);
      expect(project.kind, SwiftProjectKind.xcodeProject);
      expect(
        project.containerPath,
        p.join(root.path, 'Nested', 'Target.xcodeproj'),
      );
      expect(project.scheme, 'NestedScheme');

      // Level 1: CLI --project beats xcross_project.yaml `swift.project`.
      project = discovery.discover(
        root.path,
        options: const SwiftBuildOptions(projectPath: 'Main.xcworkspace'),
      );
      expect(project.kind, SwiftProjectKind.xcodeWorkspace);
      expect(project.containerPath, p.join(root.path, 'Main.xcworkspace'));
    },
  );

  test(
    'discovers versioned Package@swift-*.swift choosing highest version',
    () {
      writeFile('Package@swift-5.9.swift', '''
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "OldPkg", platforms: [.iOS(.v16)])
''');
      writeFile('Package@swift-6.0.swift', '''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "NewPkg", platforms: [.iOS(.v17)])
''');

      final project = discovery.discover(root.path);
      expect(project.kind, SwiftProjectKind.swiftPackage);
      expect(
        project.containerPath,
        p.join(root.path, 'Package@swift-6.0.swift'),
      );
      expect(project.appName, 'NewPkg');
      expect(project.iosDeploymentTarget, '17.0');
    },
  );

  test('errors on multiple .xcworkspace or multiple .xcodeproj bundles', () {
    makeDir('A.xcworkspace');
    makeDir('B.xcworkspace');
    expect(
      () => discovery.discover(root.path),
      throwsA(
        isA<XcrossError>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('Multiple .xcworkspace'),
            contains('--project'),
            contains('xcross_project.yaml'),
          ),
        ),
      ),
    );

    Directory(p.join(root.path, 'A.xcworkspace')).deleteSync(recursive: true);
    Directory(p.join(root.path, 'B.xcworkspace')).deleteSync(recursive: true);
    makeDir('One.xcodeproj');
    makeDir('Two.xcodeproj');
    expect(
      () => discovery.discover(root.path),
      throwsA(
        isA<XcrossError>().having(
          (e) => e.message,
          'message',
          allOf(contains('Multiple .xcodeproj'), contains('--project')),
        ),
      ),
    );
  });

  test(
    'rejects scheme for SwiftPM projects from CLI or xcross_project.yaml',
    () {
      writeFile('Package.swift', '''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "App")
''');

      expect(
        () => discovery.discover(
          root.path,
          options: const SwiftBuildOptions(scheme: 'App'),
        ),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('Schemes are not supported for SwiftPM'),
          ),
        ),
      );

      writeFile('xcross_project.yaml', 'swift:\n  scheme: App\n');
      expect(
        () => discovery.discover(root.path),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('Schemes are not supported for SwiftPM'),
          ),
        ),
      );
    },
  );

  test(
    'resolves SwiftPM metadata with xcross_project.yaml extensions and CLI overrides',
    () {
      writeFile('Package.swift', '''
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "MainApp",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "MainApp", targets: ["MainApp"]),
        .library(name: "MyWidget", targets: ["MyWidget"]),
    ],
    targets: [
        .target(name: "MainApp"),
        .target(name: "MyWidget"),
    ]
)
''');
      writeFile('xcross_project.yaml', '''
swift:
  org_id: com.example
  extensions:
    - product: MyWidget
      info_path: Support/Widget-Info.plist
''');

      final discovered = discovery.discover(root.path);
      expect(discovered.product, 'MainApp');
      expect(discovered.bundleId, 'com.example.MainApp');
      expect(discovered.appName, 'MainApp');
      expect(
        discovered.projectConfigPath,
        p.join(root.path, 'xcross_project.yaml'),
      );
      expect(discovered.manifestInfo?.name, 'MainApp');

      final overridden = discovery.discover(
        root.path,
        options: const SwiftBuildOptions(
          bundleId: 'com.override.App',
          appName: 'Custom Display',
        ),
      );
      expect(overridden.bundleId, 'com.override.App');
      expect(overridden.appName, 'Custom Display');
    },
  );

  test(
    'extracts bundleId, product, and deployment target from .xcodeproj and .xcworkspace',
    () {
      writeFile('Demo.xcodeproj/project.pbxproj', _samplePbxproj);
      writeFile('Demo.xcworkspace/contents.xcworkspacedata', '''
<?xml version="1.0" encoding="UTF-8"?>
<Workspace version = "1.0">
   <FileRef location = "group:Demo.xcodeproj">
   </FileRef>
</Workspace>
''');

      final fromWorkspace = discovery.discover(
        root.path,
        options: const SwiftBuildOptions(
          configuration: SwiftConfiguration.release,
        ),
      );
      expect(fromWorkspace.kind, SwiftProjectKind.xcodeWorkspace);
      expect(fromWorkspace.product, 'DemoApp');
      expect(fromWorkspace.bundleId, 'com.example.demo.release');
      expect(fromWorkspace.iosDeploymentTarget, '16.0');
    },
  );

  test(
    'preserves project build settings and built-in variables when target attaches xcconfig',
    () {
      writeFile('Demo.xcodeproj/project.pbxproj', _xcconfigPbxproj);
      writeFile('Config.xcconfig', r'''
MARKETING_VERSION = 1.2.3
PRODUCT_BUNDLE_IDENTIFIER = $(BUNDLE_ORG).$(TARGET_NAME)
OTHER_LDFLAGS = $(inherited) -ObjC
''');

      final discovered = discovery.discover(
        root.path,
        options: const SwiftBuildOptions(
          configuration: SwiftConfiguration.release,
        ),
      );
      expect(discovered.product, 'DemoApp');
      expect(discovered.bundleId, 'com.example.Demo');
      expect(discovered.iosDeploymentTarget, '17.0');

      final host = detectPlatformHost();
      final pbx = PbxProjectReader(
        host.fileSystem,
        paths,
      ).parseFile(p.join(root.path, 'Demo.xcodeproj', 'project.pbxproj'))!;
      final resolved = SwiftProjectDiscovery.resolveLayeredBuildSettings(
        pbx,
        fileSystem: host.fileSystem,
        paths: paths,
        xcconfigResolver: XcconfigResolver(host.fileSystem, paths),
        xcodeprojPath: p.join(root.path, 'Demo.xcodeproj'),
        target: pbx.applicationTarget!,
        configuration: 'Release',
      );
      expect(resolved['IPHONEOS_DEPLOYMENT_TARGET'], '17.0');
      expect(resolved['MARKETING_VERSION'], '1.2.3');
      expect(resolved['OTHER_LDFLAGS'], '-lsqlite3 -ObjC');
      expect(resolved['CONFIGURATION'], 'Release');
      expect(resolved['PROJECT_NAME'], 'Demo');
    },
  );

  test(
    'canonicalizes relative root via normalize(absolute(root)) and infers swift package init product',
    () {
      writeFile('Package.swift', '''
// swift-tools-version: 6.3
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "InitExec",
    targets: [
        // Targets are the basic building blocks of a package, defining a module or a test suite.
        // Targets can depend on other targets in this package and products from dependencies.
        .executableTarget(
            name: "InitExec"
        ),
    ],
    swiftLanguageModes: [.v6]
)
''');

      final host = detectPlatformHost();
      final subDir = Directory(p.join(root.path, 'sub'))..createSync();
      final subPaths = p.Context(style: paths.style, current: subDir.path);
      final subDiscovery = SwiftProjectDiscovery(host.fileSystem, subPaths);

      final discovered = subDiscovery.discover('..');
      expect(discovered.root, p.normalize(p.absolute(root.path)));
      expect(discovered.product, 'InitExec');
      expect(discovered.appName, 'InitExec');
    },
  );

  test(
    r'resolveLayeredBuildSettings evaluates conditional [sdk]/[config]/[arch] and ${inherited}',
    () {
      writeFile('Cond.xcodeproj/project.pbxproj', r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 56;
  objects = {
    P0 = {
      isa = PBXProject;
      buildConfigurationList = PL;
      targets = (T1);
    };
    PL = { isa = XCConfigurationList; buildConfigurations = (PR); };
    PR = {
      isa = XCBuildConfiguration;
      name = Release;
      buildSettings = {
        OTHER_LDFLAGS = "-ObjC";
        "OTHER_LDFLAGS[sdk=iphoneos*]" = "$(inherited) -lproj";
      };
    };
    T1 = {
      isa = PBXNativeTarget;
      name = CondApp;
      productType = "com.apple.product-type.application";
      buildConfigurationList = TL;
    };
    TL = { isa = XCConfigurationList; buildConfigurations = (TR); };
    TR = {
      isa = XCBuildConfiguration;
      name = Release;
      buildSettings = {
        PRODUCT_NAME = CondApp;
        PRODUCT_BUNDLE_IDENTIFIER = "com.example.base";
        "PRODUCT_BUNDLE_IDENTIFIER[config=Release]" = "com.example.rel";
        "PRODUCT_BUNDLE_IDENTIFIER[sdk=iphonesimulator*]" = "com.example.sim";
        "OTHER_LDFLAGS[sdk=iphoneos*]" = "${inherited} -ltarget";
        "OTHER_LDFLAGS[sdk=iphoneos*][arch=arm64]" = "$(inherited) -larm64";
        "OTHER_LDFLAGS[sdk=iphonesimulator*]" = "$(inherited) -lsim";
        "IPHONEOS_DEPLOYMENT_TARGET[sdk=iphoneos*]" = "18.0";
      };
    };
  };
  rootObject = P0;
}
''');

      final discovered = discovery.discover(
        root.path,
        options: const SwiftBuildOptions(
          configuration: SwiftConfiguration.release,
        ),
      );
      expect(discovered.bundleId, 'com.example.rel');
      expect(discovered.iosDeploymentTarget, '18.0');

      final host = detectPlatformHost();
      final pbx = PbxProjectReader(
        host.fileSystem,
        paths,
      ).parseFile(p.join(root.path, 'Cond.xcodeproj', 'project.pbxproj'))!;
      final resolved = SwiftProjectDiscovery.resolveLayeredBuildSettings(
        pbx,
        fileSystem: host.fileSystem,
        paths: paths,
        xcconfigResolver: XcconfigResolver(host.fileSystem, paths),
        xcodeprojPath: p.join(root.path, 'Cond.xcodeproj'),
        target: pbx.applicationTarget!,
        configuration: 'Release',
      );
      expect(resolved['PRODUCT_BUNDLE_IDENTIFIER'], 'com.example.rel');
      expect(resolved['OTHER_LDFLAGS'], '-ObjC -lproj -ltarget -larm64');
    },
  );

  test(
    'resolves workspace project via XcworkspaceReader and selected Xcscheme',
    () {
      writeFile('Modules/Lib.xcodeproj/project.pbxproj', r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 56;
  objects = {
    P0 = { isa = PBXProject; buildConfigurationList = PL; targets = (T1); };
    PL = { isa = XCConfigurationList; buildConfigurations = (PR); };
    PR = { isa = XCBuildConfiguration; name = Release; buildSettings = {}; };
    T1 = {
      isa = PBXNativeTarget;
      name = LibTarget;
      productType = "com.apple.product-type.framework";
      buildConfigurationList = TL;
    };
    TL = { isa = XCConfigurationList; buildConfigurations = (TR); };
    TR = { isa = XCBuildConfiguration; name = Release; buildSettings = { PRODUCT_NAME = LibTarget; }; };
  };
  rootObject = P0;
}
''');
      writeFile('Apps/Alpha.xcodeproj/project.pbxproj', _samplePbxproj);
      writeFile('Apps/Beta.XCODEPROJ/project.pbxproj', r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  objectVersion = 56;
  objects = {
    P0 = { isa = PBXProject; buildConfigurationList = PL; targets = (TB); };
    PL = { isa = XCConfigurationList; buildConfigurations = (PR); };
    PR = { isa = XCBuildConfiguration; name = Release; buildSettings = { IPHONEOS_DEPLOYMENT_TARGET = 18.2; }; };
    TB = {
      isa = PBXNativeTarget;
      name = BetaTarget;
      productName = BetaApp;
      productType = "com.apple.product-type.application";
      buildConfigurationList = TL;
    };
    TL = { isa = XCConfigurationList; buildConfigurations = (TR); };
    TR = {
      isa = XCBuildConfiguration;
      name = Release;
      buildSettings = {
        PRODUCT_NAME = BetaApp;
        PRODUCT_BUNDLE_IDENTIFIER = "com.example.beta";
      };
    };
  };
  rootObject = P0;
}
''');
      writeFile('Suite.xcworkspace/contents.xcworkspacedata', '''
<?xml version="1.0" encoding="UTF-8"?>
<Workspace version = "1.0">
  <Group location = "group:Modules">
    <FileRef location = "group:Lib.xcodeproj"></FileRef>
  </Group>
  <Group location = "container:">
    <FileRef location = "group:Apps/Alpha.xcodeproj"></FileRef>
    <FileRef location = "self:../Apps/Beta.XCODEPROJ"></FileRef>
  </Group>
</Workspace>
''');
      writeFile(
        'Suite.xcworkspace/xcshareddata/xcschemes/LaunchBeta.xcscheme',
        '''
<?xml version="1.0" encoding="UTF-8"?>
<Scheme version = "1.7">
  <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
    <BuildActionEntries>
      <BuildActionEntry buildForRunning = "YES">
        <BuildableReference
          BuildableIdentifier = "primary"
          BlueprintIdentifier = "T1"
          BuildableName = "LibTarget.framework"
          BlueprintName = "LibTarget"
          ReferencedContainer = "container:Modules/Lib.xcodeproj">
        </BuildableReference>
      </BuildActionEntry>
      <BuildActionEntry buildForRunning = "YES">
        <BuildableReference
          BuildableIdentifier = "primary"
          BlueprintIdentifier = "TB"
          BuildableName = "BetaApp.app"
          BlueprintName = "BetaTarget"
          ReferencedContainer = "container:Apps/Beta.XCODEPROJ">
        </BuildableReference>
      </BuildActionEntry>
    </BuildActionEntries>
  </BuildAction>
  <LaunchAction buildConfiguration = "Debug">
    <BuildableProductRunnable>
      <BuildableReference
        BuildableIdentifier = "primary"
        BlueprintIdentifier = "TB"
        BuildableName = "BetaApp.app"
        BlueprintName = "BetaTarget"
        ReferencedContainer = "container:Apps/Beta.XCODEPROJ">
      </BuildableReference>
    </BuildableProductRunnable>
  </LaunchAction>
  <ArchiveAction buildConfiguration = "Release" />
</Scheme>
''',
      );

      final selected = discovery.discover(
        root.path,
        options: const SwiftBuildOptions(
          configuration: SwiftConfiguration.release,
          scheme: 'LaunchBeta',
        ),
      );
      expect(selected.kind, SwiftProjectKind.xcodeWorkspace);
      expect(selected.product, 'BetaApp');
      expect(selected.bundleId, 'com.example.beta');
      expect(selected.iosDeploymentTarget, '18.2');
    },
  );

  test(
    'errors on missing root, empty dir, or missing explicit projectPath',
    () {
      expect(
        () => discovery.discover(p.join(root.path, 'missing')),
        throwsA(isA<XcrossError>()),
      );
      expect(() => discovery.discover(root.path), throwsA(isA<XcrossError>()));
      expect(
        () => discovery.discover(
          root.path,
          options: const SwiftBuildOptions(
            projectPath: 'DoesNotExist.xcodeproj',
          ),
        ),
        throwsA(isA<XcrossError>()),
      );
    },
  );
}

const _samplePbxproj = r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  classes = {
  };
  objectVersion = 56;
  objects = {
    100000000000000000000001 = {
      isa = PBXProject;
      buildConfigurationList = 200000000000000000000001;
      targets = (
        300000000000000000000001,
      );
    };
    200000000000000000000001 = {
      isa = XCConfigurationList;
      buildConfigurations = (
        400000000000000000000001,
        400000000000000000000002,
      );
    };
    400000000000000000000001 = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = {
        IPHONEOS_DEPLOYMENT_TARGET = 16.0;
      };
    };
    400000000000000000000002 = {
      isa = XCBuildConfiguration;
      name = Release;
      buildSettings = {
        IPHONEOS_DEPLOYMENT_TARGET = 16.0;
      };
    };
    300000000000000000000001 = {
      isa = PBXNativeTarget;
      name = Demo;
      productName = DemoApp;
      productType = "com.apple.product-type.application";
      buildConfigurationList = 200000000000000000000002;
    };
    200000000000000000000002 = {
      isa = XCConfigurationList;
      buildConfigurations = (
        400000000000000000000003,
        400000000000000000000004,
      );
    };
    400000000000000000000003 = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = {
        PRODUCT_NAME = DemoApp;
        PRODUCT_BUNDLE_IDENTIFIER = "com.example.demo.debug";
      };
    };
      400000000000000000000004 = {
      isa = XCBuildConfiguration;
      name = Release;
      buildSettings = {
        PRODUCT_NAME = DemoApp;
        PRODUCT_BUNDLE_IDENTIFIER = "com.example.demo.release";
      };
    };
  };
  rootObject = 100000000000000000000001;
}
''';

const _xcconfigPbxproj = r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  classes = {
  };
  objectVersion = 56;
  objects = {
    100000000000000000000001 = {
      isa = PBXProject;
      mainGroup = 100000000000000000000002;
      buildConfigurationList = 200000000000000000000001;
      targets = (
        300000000000000000000001,
      );
    };
    100000000000000000000002 = {
      isa = PBXGroup;
      children = (
        500000000000000000000001,
      );
      sourceTree = "<group>";
    };
    500000000000000000000001 = {
      isa = PBXFileReference;
      path = Config.xcconfig;
      sourceTree = "<group>";
    };
    200000000000000000000001 = {
      isa = XCConfigurationList;
      buildConfigurations = (
        400000000000000000000001,
        400000000000000000000002,
      );
    };
    400000000000000000000001 = {
      isa = XCBuildConfiguration;
      name = Debug;
      buildSettings = {
        IPHONEOS_DEPLOYMENT_TARGET = 17.0;
        BUNDLE_ORG = com.example;
        OTHER_LDFLAGS = "-lsqlite3";
      };
    };
    400000000000000000000002 = {
      isa = XCBuildConfiguration;
      name = Release;
      buildSettings = {
        IPHONEOS_DEPLOYMENT_TARGET = 17.0;
        BUNDLE_ORG = com.example;
        OTHER_LDFLAGS = "-lsqlite3";
      };
    };
    300000000000000000000001 = {
      isa = PBXNativeTarget;
      name = Demo;
      productName = DemoApp;
      productType = "com.apple.product-type.application";
      buildConfigurationList = 200000000000000000000002;
    };
    200000000000000000000002 = {
      isa = XCConfigurationList;
      buildConfigurations = (
        400000000000000000000003,
        400000000000000000000004,
      );
    };
    400000000000000000000003 = {
      isa = XCBuildConfiguration;
      name = Debug;
      baseConfigurationReference = 500000000000000000000001;
      buildSettings = {
        PRODUCT_NAME = DemoApp;
      };
    };
    400000000000000000000004 = {
      isa = XCBuildConfiguration;
      name = Release;
      baseConfigurationReference = 500000000000000000000001;
      buildSettings = {
        PRODUCT_NAME = DemoApp;
      };
    };
  };
  rootObject = 100000000000000000000001;
}
''';
