// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_app_pack_operation.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project.dart';

import 'support/swift_builder_fixtures.dart';

void main() {
  late SwiftBuilderFixtureHarness harness;

  setUp(() {
    harness = SwiftBuilderFixtureHarness.create();
  });

  tearDown(() => harness.dispose());

  test(
    'installs before workspace discovery and links and stages Pods once',
    () async {
      harness.dispose();
      late final String root;
      var installs = 0;
      harness = SwiftBuilderFixtureHarness.create(
        onToolRun: (tool, args, dir) {
          if (tool != 'pod') return null;
          installs++;
          expect(args, ['install']);
          expect(dir, harness.host.paths.ioPath(root));
          void write(String relative, String contents) {
            File(harness.paths.joinAll([root, ...relative.split('/')]))
              ..parent.createSync(recursive: true)
              ..writeAsStringSync(contents);
          }

          write('Demo.xcworkspace/contents.xcworkspacedata', '''
<Workspace version="1.0">
  <FileRef location="group:Pods/Pods.xcodeproj"/>
  <FileRef location="group:Demo.xcodeproj"/>
</Workspace>''');
          write('Demo.xcodeproj/project.pbxproj', '''
{ rootObject = ROOT; objects = {
 ROOT = { isa = PBXProject; targets = (APP); };
 APP = { isa = PBXNativeTarget; name = Demo; productType = "com.apple.product-type.application"; buildConfigurationList = CFG; buildPhases = (CP, CUSTOM, SRC, FW); };
 CFG = { isa = XCConfigurationList; buildConfigurations = (DBG); };
 DBG = { isa = XCBuildConfiguration; name = Debug; buildSettings = { PRODUCT_NAME = Demo; GENERATE_INFOPLIST_FILE = YES; PRODUCT_BUNDLE_IDENTIFIER = com.example.demo; }; };
 CP = { isa = PBXShellScriptBuildPhase; name = "[CP] Copy Pods Resources"; shellScript = "echo hi"; };
 CUSTOM = { isa = PBXShellScriptBuildPhase; name = "[CP-User] Custom"; shellScript = "echo hi"; };
 SRC = { isa = PBXSourcesBuildPhase; files = (BF); };
 BF = { isa = PBXBuildFile; fileRef = MAIN; };
 MAIN = { isa = PBXFileReference; path = main.swift; sourceTree = SOURCE_ROOT; };
 FW = { isa = PBXFrameworksBuildPhase; files = (LINK); };
 LINK = { isa = PBXBuildFile; fileRef = STUB; };
 STUB = { isa = PBXFileReference; path = Pods_Demo.framework; sourceTree = BUILT_PRODUCTS_DIR; };
}; }''');
          write('main.swift', 'import Widget\n');
          write('Pods/Pods.xcodeproj/project.pbxproj', '''
{ rootObject = ROOT; objects = {
 ROOT = { isa = PBXProject; targets = (ALL, W, B); };
 B = { isa = PBXNativeTarget; name = "Widget-Assets"; productReference = PRODUCT; productType = "com.apple.product-type.bundle"; buildPhases = (RES); };
 PRODUCT = { isa = PBXFileReference; path = Assets.bundle; sourceTree = BUILT_PRODUCTS_DIR; };
 RES = { isa = PBXResourcesBuildPhase; files = (RB); };
 RB = { isa = PBXBuildFile; fileRef = TXT; };
 TXT = { isa = PBXFileReference; path = message.txt; sourceTree = SOURCE_ROOT; };
 ALL = { isa = PBXNativeTarget; name = "Pods-Demo"; dependencies = (DEP); };
 DEP = { isa = PBXTargetDependency; target = W; };
 W = { isa = PBXNativeTarget; name = Widget; productType = "com.apple.product-type.library.static"; buildPhases = (SRC, HDR); };
 SRC = { isa = PBXSourcesBuildPhase; files = (BF); };
 BF = { isa = PBXBuildFile; fileRef = C; };
 C = { isa = PBXFileReference; path = widget.c; sourceTree = SOURCE_ROOT; };
 HDR = { isa = PBXHeadersBuildPhase; files = (BH); };
 BH = { isa = PBXBuildFile; fileRef = H; settings = { ATTRIBUTES = (Public); }; };
 H = { isa = PBXFileReference; path = widget.h; sourceTree = SOURCE_ROOT; };
}; }''');
          write('Pods/widget.c', 'int widget(void) {return 1;}');
          write('Pods/widget.h', 'int widget(void);');
          write('Pods/message.txt', 'hello');
          write(
            'Pods/Target Support Files/Pods-Demo/Pods-Demo-resources-Debug-input-files.xcfilelist',
            r'''
${PODS_ROOT}/message.txt
${PODS_CONFIGURATION_BUILD_DIR}/Widget/Assets.bundle''',
          );
          return null;
        },
      );
      final h = harness;
      final paths = h.paths;
      root = paths.join(h.rootDir.path, 'Nested');
      File(paths.join(root, 'Podfile'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync("target 'Demo' do\nend");
      final pod = paths.join(h.fakeBinDir, h.host.paths.executableName('pod'));
      File(pod).writeAsStringSync('');
      h.host.fileSystem.makeExecutable(pod);
      final target = h.simulatorTarget();
      final result =
          await SwiftAppPackOperation(
            target,
            runner: h.runner,
            darwinLocations: h.darwinLocations,
            swiftPmBuilder: h.createSwiftPmBuilder(target),
            commandLineSpiller: const PassthroughCommandLineSpiller(),
            sdkInstallBundle: h.sdkBundleDir,
          ).pack(
            projectRoot: h.rootDir.path,
            options: const SwiftBuildOptions(
              projectPath: 'Nested/Demo.xcworkspace',
            ),
          );
      expect(
        File(paths.join(result.outputPath, 'message.txt')).readAsStringSync(),
        'hello',
      );
      expect(
        File(
          paths.join(result.outputPath, 'Assets.bundle', 'message.txt'),
        ).readAsStringSync(),
        'hello',
      );
      final commands = h.processHandler.invocations;
      expect(installs, 1);
      final swift = commands
          .where(
            (i) => paths.basenameWithoutExtension(i.executable) == 'swiftc',
          )
          .expand((i) => i.arguments)
          .toList();
      expect(swift.where((arg) => arg.endsWith('libWidget.a')), hasLength(1));
      expect(swift.join(' '), contains('Widget.modulemap'));
      expect(swift.join(' '), isNot(contains('Pods_Demo')));
      final warnings = h.logOutput.stderrLines.join('\n');
      expect(warnings, contains('[CP-User] Custom'));
      expect(warnings, isNot(contains('[CP] Copy Pods Resources')));
    },
  );

  test(
    'withSeams dispatches project discovery and enforces simulator --ipa rejection',
    () async {
      final ctx = harness.paths;
      final root = ctx.join(harness.rootDir.path, 'SeamProj');
      Directory(root).createSync(recursive: true);

      SwiftProject? packedProject;
      final simTarget = harness.simulatorTarget();
      final op = SwiftAppPackOperation.withSeams(
        simTarget,
        runner: harness.runner,
        darwinLocations: harness.darwinLocations,
        swiftPmBuilder: harness.createSwiftPmBuilder(simTarget),
        commandLineSpiller: const PassthroughCommandLineSpiller(),
        currentDirectory: () => root,
        detectProject: (dir, {required options}) async => SwiftProject(
          root: dir,
          kind: SwiftProjectKind.swiftPackage,
          containerPath: ctx.join(dir, 'Package.swift'),
          bundleId: 'com.acme.seam',
        ),
        packProject: (project, {required options}) async {
          packedProject = project;
          return PackResult(
            outputPath: ctx.join(project.root, 'build', 'Seam.app'),
            bundleId: 'com.acme.seam',
            projectRoot: project.root,
          );
        },
      );

      await expectLater(
        op.pack(options: const SwiftBuildOptions(ipa: true)),
        throwsA(isA<XcrossError>()),
      );
      expect(packedProject, isNull);

      final result = await op.pack();
      expect(packedProject?.bundleId, 'com.acme.seam');
      expect(result.bundleId, 'com.acme.seam');
      expect(result.kind, PackOutputKind.app);
    },
  );

  test(
    'SwiftAppPackOperation discovers and builds SwiftPM executable project end-to-end',
    () async {
      final ctx = harness.paths;
      final pkgRoot = ctx.join(harness.rootDir.path, 'RealPkg');
      Directory(
        ctx.join(pkgRoot, 'Sources', 'RealPkg'),
      ).createSync(recursive: true);
      File(
        ctx.join(pkgRoot, 'Sources', 'RealPkg', 'main.swift'),
      ).writeAsStringSync('print("ok")\n');
      File(ctx.join(pkgRoot, 'Package.swift')).writeAsStringSync('''
// swift-tools-version: 5.9
import PackageDescription
let package = Package(
  name: "RealPkg",
  platforms: [.iOS(.v16)],
  products: [.executable(name: "RealPkg", targets: ["RealPkg"])],
  targets: [.executableTarget(name: "RealPkg")]
)
''');
      harness.processHandler.dumpPackageByDirectory[ctx.normalize(
        pkgRoot,
      )] = jsonEncode({
        'name': 'RealPkg',
        'platforms': [
          {'platformName': 'ios', 'version': '16.0'},
        ],
        'products': [
          {
            'name': 'RealPkg',
            'type': {'executable': null},
            'targets': ['RealPkg'],
          },
        ],
        'targets': [
          {
            'name': 'RealPkg',
            'type': 'executable',
            'path': 'Sources/RealPkg',
            'resources': <Object?>[],
            'dependencies': <Object?>[],
          },
        ],
      });

      final simTarget = harness.simulatorTarget();
      final op = SwiftAppPackOperation(
        simTarget,
        runner: harness.runner,
        darwinLocations: harness.darwinLocations,
        swiftPmBuilder: harness.createSwiftPmBuilder(simTarget),
        commandLineSpiller: const PassthroughCommandLineSpiller(),
        sdkInstallBundle: harness.sdkBundleDir,
      );

      final result = await op.pack(projectRoot: pkgRoot);
      expect(Directory(result.outputPath).existsSync(), isTrue);
      expect(File(ctx.join(result.outputPath, 'RealPkg')).existsSync(), isTrue);
      expect(
        File(ctx.join(result.outputPath, 'Info.plist')).existsSync(),
        isTrue,
      );
    },
  );

  test('normalizes dot-segment projectRoot before dispatching', () async {
    final ctx = harness.paths;
    final pkgRoot = ctx.join(harness.rootDir.path, 'DotPkg');
    Directory(
      ctx.join(pkgRoot, 'Sources', 'DotPkg'),
    ).createSync(recursive: true);
    File(ctx.join(pkgRoot, 'Package.swift')).writeAsStringSync('''
// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "DotPkg",
    platforms: [.iOS("16.0")],
    products: [.executable(name: "DotPkg", targets: ["DotPkg"])],
    targets: [.executableTarget(name: "DotPkg")]
)
''');
    File(
      ctx.join(pkgRoot, 'Sources', 'DotPkg', 'main.swift'),
    ).writeAsStringSync('@main struct App { static func main() {} }\n');

    final unnormalizedRoot = ctx.join(
      harness.rootDir.path,
      'nested',
      '..',
      '.',
      'DotPkg',
    );
    final simTarget = harness.simulatorTarget();
    final op = SwiftAppPackOperation(
      simTarget,
      runner: harness.runner,
      darwinLocations: harness.darwinLocations,
      swiftPmBuilder: harness.createSwiftPmBuilder(simTarget),
      commandLineSpiller: const PassthroughCommandLineSpiller(),
      sdkInstallBundle: harness.sdkBundleDir,
    );

    final result = await op.pack(projectRoot: unnormalizedRoot);
    final expectedNormalized = ctx.normalize(ctx.absolute(pkgRoot));
    expect(result.projectRoot, expectedNormalized);
    expect(result.projectRoot, isNot(contains('..')));
  });
}
