// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/artifact/app_entitlements.dart';
import 'package:xcross/src/shared/swift_app/builder/native_target_compiler.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_assembler.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_resources.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_info_plist.dart';
import 'package:xcross/src/shared/swift_app/builder/swiftpm_app_builder.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project.dart';
import 'package:xcross/src/shared/swift_app/project/swiftpm_manifest_info.dart';
import 'package:xcross/src/shared/swift_app/project/xtool_config.dart';

import 'support/swift_builder_fixtures.dart';

void main() {
  test(
    'builds xtool 2.0.0 library SwiftPM app via wrapper in workspace.packages without mutating source dir, compiling nested bundle resources, dylibs, icon, extensions, and simulator signing',
    () async {
      late SwiftBuilderFixtureHarness harness;
      harness = SwiftBuilderFixtureHarness.create(
        onSwiftBuild: (args, outDir, scratchDir) {
          final ctx = harness.paths;
          // Emit a nested resource bundle containing .xcassets & .xcstrings,
          // plus a sibling dynamic dylib to test wrapping into Frameworks/.
          final resBundle = ctx.join(outDir, 'DemoApp_DemoApp.bundle');
          final nestedAssets = ctx.join(resBundle, 'Assets.xcassets');
          Directory(
            ctx.join(nestedAssets, 'Tint.colorset'),
          ).createSync(recursive: true);
          File(
            ctx.join(nestedAssets, 'Contents.json'),
          ).writeAsStringSync('{"info":{"author":"xcode","version":1}}');
          File(
            ctx.join(nestedAssets, 'Tint.colorset', 'Contents.json'),
          ).writeAsStringSync(
            jsonEncode({
              'colors': [
                {
                  'color': {
                    'color-space': 'srgb',
                    'components': {
                      'alpha': '1.000',
                      'blue': '0.900',
                      'green': '0.400',
                      'red': '0.100',
                    },
                  },
                  'idiom': 'universal',
                },
              ],
              'info': {'author': 'xcode', 'version': 1},
            }),
          );
          File(ctx.join(resBundle, 'Strings.xcstrings')).writeAsStringSync(
            jsonEncode({
              'sourceLanguage': 'en',
              'version': '1.0',
              'strings': {
                'hi': {
                  'localizations': {
                    'en': {
                      'stringUnit': {'state': 'translated', 'value': 'Hi'},
                    },
                  },
                },
              },
            }),
          );
          File(
            ctx.join(outDir, 'libDepPlugin.dylib'),
          ).writeAsBytesSync(linkableMachODylib());
        },
      );

      try {
        final ctx = harness.paths;
        final pkgRoot = ctx.join(harness.rootDir.path, 'DemoApp');
        Directory(
          ctx.join(pkgRoot, 'Sources', 'DemoApp'),
        ).createSync(recursive: true);
        Directory(
          ctx.join(pkgRoot, 'Sources', 'DemoWidget'),
        ).createSync(recursive: true);
        File(
          ctx.join(pkgRoot, 'Sources', 'DemoApp', 'App.swift'),
        ).writeAsStringSync('@main struct App {}\n');
        File(
          ctx.join(pkgRoot, 'Sources', 'DemoWidget', 'Widget.swift'),
        ).writeAsStringSync('struct Widget {}\n');
        File(
          ctx.join(pkgRoot, 'Package.swift'),
        ).writeAsStringSync('// swift-tools-version: 5.9\n');

        final extPlistPath = ctx.join(pkgRoot, 'Widget-Info.plist');
        File(extPlistPath).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>NSExtension</key>
  <dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict>
</dict></plist>
''');

        final iconPath = ctx.join(pkgRoot, 'Icon.png');
        final iconImg = img.Image(width: 120, height: 120);
        img.fill(iconImg, color: img.ColorRgb8(255, 80, 20));
        File(iconPath).writeAsBytesSync(img.encodePng(iconImg));

        final extraFile = ctx.join(pkgRoot, 'extra.txt');
        File(extraFile).writeAsStringSync('hello');

        const manifest = SwiftPmManifestInfo(
          name: 'DemoApp',
          iosDeploymentTarget: '17.0',
          products: [
            SwiftPmProductInfo(
              name: 'DemoApp',
              kind: SwiftPmProductKind.library,
              libraryKind: SwiftPmLibraryKind.automatic,
              targets: ['DemoApp'],
            ),
          ],
          targets: [
            SwiftPmTargetInfo(
              name: 'DemoApp',
              type: SwiftPmTargetType.regular,
              path: 'Sources/DemoApp',
            ),
            SwiftPmTargetInfo(
              name: 'DemoWidget',
              type: SwiftPmTargetType.regular,
              path: 'Sources/DemoWidget',
            ),
          ],
        );

        const xtool = XtoolConfig(
          version: 1,
          bundleID: 'com.acme.demoapp',
          iconPath: 'Icon.png',
          resources: ['extra.txt'],
          extensions: [
            XtoolExtensionConfig(
              product: 'DemoWidget',
              infoPath: 'Widget-Info.plist',
            ),
          ],
        );

        final snapshotBefore = sortedSourcePaths(pkgRoot);

        final target = harness.simulatorTarget();
        final toolchain = harness.resolveSyncFixtureToolchain(target);
        final swiftPmBuilder = harness.createSwiftPmBuilder(target);
        final resources = SwiftBundleResources(
          fileSystem: harness.host.fileSystem,
          paths: ctx,
          log: harness.log,
        );
        final builder = SwiftPmAppBuilder(
          runner: harness.runner,
          target: target,
          toolchain: toolchain,
          swiftPmBuilder: swiftPmBuilder,
          compiler: NativeTargetCompiler(
            runner: harness.runner,
            toolchain: toolchain,
          ),
          resources: resources,
          infoPlist: SwiftInfoPlist(
            fileSystem: harness.host.fileSystem,
            paths: ctx,
            target: target,
            log: harness.log,
          ),
          assembler: SwiftBundleAssembler(
            target: target,
            resources: resources,
            log: harness.log,
          ),
        );

        final result = await builder.build(
          SwiftProject(
            root: pkgRoot,
            kind: SwiftProjectKind.swiftPackage,
            containerPath: ctx.join(pkgRoot, 'Package.swift'),
            xtoolConfig: xtool,
            bundleId: 'com.acme.demoapp',
            appName: 'DemoApp',
            iosDeploymentTarget: '17.0',
            manifestInfo: manifest,
          ),
          options: const SwiftBuildOptions(),
        );

        // User's source directory must not be mutated (wrapper lives in workspace.packages).
        expect(sortedSourcePaths(pkgRoot), snapshotBefore);

        final workspace = swiftPmBuilder.workspaceFor(
          pkgRoot,
          environment: harness.runner.effectiveEnvironment,
        );
        final wrapperPkg = ctx.join(
          workspace.packages,
          'DemoApp-app',
          'Package.swift',
        );
        expect(File(wrapperPkg).existsSync(), isTrue);
        final wrapperManifest = File(wrapperPkg).readAsStringSync();
        expect(wrapperManifest, contains('platforms: [.iOS("17.0")]'));
        expect(wrapperManifest, isNot(contains('.iOS(.v')));
        expect(wrapperManifest, contains('package: "demoapp"'));
        expect(wrapperManifest, isNot(contains('package: "DemoApp"')));
        expect(
          File(
            ctx.join(
              workspace.packages,
              'DemoApp-app',
              'Sources',
              'DemoAppAppWrapper',
              'stub.c',
            ),
          ).existsSync(),
          isTrue,
        );

        // Build command must not double-wrap -Xlinker arguments.
        final swiftBuildInvocations = harness.processHandler.invocations.where(
          (i) => i.arguments.contains('DemoAppAppWrapper'),
        );
        expect(swiftBuildInvocations, isNotEmpty);
        for (final call in swiftBuildInvocations) {
          expect(
            call.arguments.join(' '),
            isNot(contains('-Xswiftc -Xlinker -Xswiftc -Xlinker')),
          );
        }

        // Warmup target runs for library wrapper when host policy enables warmup.
        expect(
          harness.processHandler.invocations.any(
            (i) => i.arguments.contains('XcrossModuleWarmup'),
          ),
          swiftPmBuilder.engine.hostPolicy.warmsImplicitModules,
        );

        // Nested .bundle compiled its .xcassets and .xcstrings.
        final copiedBundle = ctx.join(
          result.outputPath,
          'DemoApp_DemoApp.bundle',
        );
        expect(File(ctx.join(copiedBundle, 'Assets.car')).existsSync(), isTrue);
        expect(
          File(
            ctx.join(copiedBundle, 'en.lproj', 'Strings.strings'),
          ).existsSync(),
          isTrue,
        );

        // Sibling dylib wrapped as Frameworks/<Product>.framework and ad-hoc signed.
        final wrappedDylib = ctx.join(
          result.outputPath,
          'Frameworks',
          'DepPlugin.framework',
          'DepPlugin',
        );
        expect(File(wrappedDylib).existsSync(), isTrue);
        expect(
          hasMachOCodeSignature(File(wrappedDylib).readAsBytesSync()),
          isTrue,
        );

        // Icon + verbatim resources copied.
        expect(
          File(ctx.join(result.outputPath, 'Icon.png')).existsSync(),
          isTrue,
        );
        expect(
          File(ctx.join(result.outputPath, 'extra.txt')).existsSync(),
          isTrue,
        );

        // Extension compiled & embedded at PlugIns/DemoWidget.appex and ad-hoc signed.
        final appexBin = ctx.join(
          result.outputPath,
          'PlugIns',
          'DemoWidget.appex',
          'DemoWidget',
        );
        expect(File(appexBin).existsSync(), isTrue);
        expect(hasMachOCodeSignature(File(appexBin).readAsBytesSync()), isTrue);

        // Binary Info.plist has CFBundleIconFile & valid PkgInfo.
        final plistBytes = File(
          ctx.join(result.outputPath, 'Info.plist'),
        ).readAsBytesSync();
        final plist =
            PropertyListSerialization.propertyListWithData(
                  ByteData.sublistView(plistBytes),
                )
                as Map<Object?, Object?>;
        expect(plist['CFBundleIconFile'], 'Icon.png');
        expect(
          File(ctx.join(result.outputPath, 'PkgInfo')).readAsStringSync(),
          'APPL????',
        );
      } finally {
        harness.dispose();
      }
    },
  );

  test(
    'builds vanilla executable SwiftPM app directly in release mode with allowModuleWarmup false and embeds device entitlements',
    () async {
      final harness = SwiftBuilderFixtureHarness.create();
      try {
        final ctx = harness.paths;
        final pkgRoot = ctx.join(harness.rootDir.path, 'CliApp');
        Directory(
          ctx.join(pkgRoot, 'Sources', 'CliApp'),
        ).createSync(recursive: true);
        File(
          ctx.join(pkgRoot, 'Sources', 'CliApp', 'main.swift'),
        ).writeAsStringSync('print("ok")\n');
        File(
          ctx.join(pkgRoot, 'Package.swift'),
        ).writeAsStringSync('// swift-tools-version: 5.9\n');

        final entitlementsFile = ctx.join(pkgRoot, 'CliApp.entitlements');
        File(entitlementsFile).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>aps-environment</key><string>production</string>
</dict></plist>
''');

        const manifest = SwiftPmManifestInfo(
          name: 'CliApp',
          iosDeploymentTarget: '17.0',
          products: [
            SwiftPmProductInfo(
              name: 'CliApp',
              kind: SwiftPmProductKind.executable,
              targets: ['CliApp'],
            ),
          ],
          targets: [
            SwiftPmTargetInfo(
              name: 'CliApp',
              type: SwiftPmTargetType.executable,
              path: 'Sources/CliApp',
            ),
          ],
        );

        final target = harness.iphoneTarget();
        final toolchain = harness.resolveSyncFixtureToolchain(target);
        final resources = SwiftBundleResources(
          fileSystem: harness.host.fileSystem,
          paths: ctx,
          log: harness.log,
        );
        final builder = SwiftPmAppBuilder(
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
            fileSystem: harness.host.fileSystem,
            paths: ctx,
            target: target,
            log: harness.log,
          ),
          assembler: SwiftBundleAssembler(
            target: target,
            resources: resources,
            log: harness.log,
          ),
        );

        final snapshotBefore = sortedSourcePaths(pkgRoot);

        final result = await builder.build(
          SwiftProject(
            root: pkgRoot,
            kind: SwiftProjectKind.swiftPackage,
            containerPath: ctx.join(pkgRoot, 'Package.swift'),
            xtoolConfig: const XtoolConfig(
              version: 1,
              entitlementsPath: 'CliApp.entitlements',
            ),
            bundleId: 'com.acme.cliapp',
            appName: 'CliApp',
            iosDeploymentTarget: '17.0',
            manifestInfo: manifest,
          ),
          options: const SwiftBuildOptions(
            configuration: SwiftConfiguration.release,
          ),
        );

        // Source dir untouched (allowModuleWarmup: false).
        expect(sortedSourcePaths(pkgRoot), snapshotBefore);
        expect(
          harness.processHandler.invocations.any(
            (i) => i.arguments.contains('XcrossModuleWarmup'),
          ),
          isFalse,
        );

        final swiftBuildCall = harness.processHandler.invocations.firstWhere(
          (i) =>
              i.arguments.contains('CliApp') &&
              i.arguments.contains('--configuration'),
        );
        expect(
          swiftBuildCall.arguments,
          containsAllInOrder(['--configuration', 'release']),
        );

        final plistBytes = File(
          ctx.join(result.outputPath, 'Info.plist'),
        ).readAsBytesSync();
        final plist =
            PropertyListSerialization.propertyListWithData(
                  ByteData.sublistView(plistBytes),
                )
                as Map<Object?, Object?>;
        expect(plist[AppEntitlements.infoPlistKey], {
          'aps-environment': 'production',
        });
      } finally {
        harness.dispose();
      }
    },
  );
}

List<String> sortedSourcePaths(String root) =>
    (Directory(root).listSync(recursive: true)
          ..sort((a, b) => a.path.compareTo(b.path)))
        .map((e) => e.path)
        .where(
          (path) =>
              !path.contains(
                '${Platform.pathSeparator}build${Platform.pathSeparator}',
              ) &&
              !path.endsWith('${Platform.pathSeparator}build'),
        )
        .toList();
