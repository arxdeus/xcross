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
