// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/shared/process/process_models.dart';
import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/host/macos/swiftpm/swiftpm_host_policy.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/apple/mach_o_code_signature.dart';
import 'package:xcross/src/shared/artifact/app_entitlements.dart';
import 'package:xcross/src/shared/artifact/embedded_extension.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_assembler.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_resources.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_info_plist.dart';
import 'package:xcross/src/shared/swift_app/builder/swiftpm_app_builder.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_config.dart';
import 'package:xcross/src/shared/swift_app/project/swiftpm_manifest_info.dart';
import 'package:xcross/src/shared/swiftpm/backend.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';

import 'support/swift_builder_fixtures.dart';

void main() {
  test(
    'builds library SwiftPM app via wrapper in workspace.packages without mutating source dir, compiling nested bundle resources, dylibs, icon, extensions, and simulator signing',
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

        const projectConfig = SwiftProjectConfig(
          bundleId: 'com.acme.demoapp',
          iconPath: 'Icon.png',
          resources: ['extra.txt'],
          extensions: [
            SwiftExtensionConfig(
              product: 'DemoWidget',
              infoPath: 'Widget-Info.plist',
            ),
          ],
        );

        final snapshotBefore = sortedSourcePaths(pkgRoot);

        final target = harness.simulatorTarget();
        final toolchain = harness.resolveSyncFixtureToolchain(target);
        final swiftPmBuilder = harness.createSwiftPmBuilder(
          target,
          backend: const NativeSwiftPmBackend(),
          hostPolicy: const FixtureModuleWarmupPolicy(),
        );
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
            projectConfig: projectConfig,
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

        expect(
          harness.processHandler.invocations.any(
            (i) => i.arguments.contains('XcrossModuleWarmup'),
          ),
          isFalse,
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

        // XML Info.plist has CFBundleIconFile & valid PkgInfo.
        final plistXml = File(
          ctx.join(result.outputPath, 'Info.plist'),
        ).readAsStringSync();
        expect(plistXml, startsWith('<?xml'));
        final plist =
            PropertyListSerialization.propertyListWithString(plistXml)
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

  for (final version in ['6.2.4', '6.3.3']) {
    final legacy = version == '6.2.4';
    test(
      'macOS SwiftPM $version uses the Xcode simulator SDK and versioned triple',
      () async {
        late final String sdk;
        var probes = 0;
        final harness = SwiftBuilderFixtureHarness.create(
          onToolRun: (tool, arguments, _) {
            if (tool == 'swift' && arguments.contains('--version')) {
              probes++;
              return CapturedProcess(
                0,
                'Swift Package Manager - Swift $version\n',
                '',
              );
            }
            if (tool != 'xcrun' || !arguments.contains('--show-sdk-path')) {
              return null;
            }
            expect(arguments, containsAllInOrder(['--sdk', 'iphonesimulator']));
            return CapturedProcess(0, '$sdk\n', '');
          },
          onSwiftBuild: (args, out, scratch) {
            if (!legacy || !args.contains('SimApp')) return;
            final destination = Directory(scratch).uri.resolve(
              'arm64-apple-ios-simulator/Products/Debug-iphonesimulator/',
            );
            Directory.fromUri(destination).parent.createSync(recursive: true);
            Directory(out).renameSync(destination.toFilePath());
          },
        );
        addTearDown(harness.dispose);
        final ctx = harness.paths;
        sdk = ctx.join(
          harness.rootDir.path,
          'Xcode Beta.app',
          'iPhoneSimulator26.5.sdk',
        );
        Directory(sdk).createSync(recursive: true);
        final target = harness.simulatorTarget();
        final builder = harness.createSwiftPmBuilder(
          target,
          hostPolicy: const MacOSSwiftPmHostPolicy(),
        );
        final package = ctx.join(harness.rootDir.path, 'SimApp');
        Directory(package).createSync();
        File(
          ctx.join(package, 'Package.swift'),
        ).writeAsStringSync('// swift-tools-version: 5.9\n');
        final workspace = builder.workspaceFor(package);
        final deployment = IosDeploymentTarget(
          '18.0',
          platform: target.buildPlatform,
        );
        final expected = ctx.join(
          workspace.scratch,
          legacy ? deployment.swiftSdkTriple : 'out',
          'Products',
          'Debug-iphonesimulator',
        );
        Directory(
          ctx.join(
            workspace.scratch,
            legacy ? 'out' : deployment.swiftSdkTriple,
            'Products',
            'Debug-iphonesimulator',
          ),
        ).createSync(recursive: true);
        expect(
          await builder.targetOutputDirectory(workspace, deployment),
          expected,
        );
        final framework = ctx.join(
          workspace.scratch,
          'artifacts',
          'Binary.xcframework',
        );
        final slice = ctx.join(framework, 'ios-arm64_x86_64-simulator');
        final device = ctx.join(framework, 'ios-arm64');
        final variant = ctx.join(
          ctx.dirname(framework),
          'Binary-Lite.xcframework',
        );
        final variantSlice = ctx.join(variant, 'ios-arm64_x86_64-simulator');
        Directory(
          ctx.join(variantSlice, 'BinaryLite.framework'),
        ).createSync(recursive: true);
        for (final path in [slice, device]) {
          Directory(
            ctx.join(path, 'Binary.framework'),
          ).createSync(recursive: true);
        }
        File(
          ctx.join(workspace.scratch, 'workspace-state.json'),
        ).writeAsStringSync(
          jsonEncode({
            'object': {
              'artifacts': [
                {'path': framework, 'targetName': 'Binary'},
                {'path': framework, 'targetName': 'Binary'},
                {'path': variant, 'targetName': 'Binary-Lite'},
                {'path': ctx.join(workspace.scratch, 'Unresolved.xcframework')},
              ],
            },
          }),
        );
        await builder.buildExecutable(
          workspace: workspace,
          packageDir: package,
          productName: 'SimApp',
          frameworkSearchPaths: const ['/frameworks'],
          deploymentTarget: deployment,
          allowModuleWarmup: false,
        );
        final call = harness.processHandler.invocations.firstWhere(
          (i) =>
              i.arguments.contains('SimApp') &&
              i.arguments.contains('--product'),
        );
        expect(
          call.arguments,
          containsAllInOrder([
            '--build-system',
            'swiftbuild',
            '--triple',
            'arm64-apple-ios18.0-simulator',
            '--sdk',
            sdk,
          ]),
        );
        expect(
          harness.processHandler.invocations
              .singleWhere((i) => i.arguments.contains('--show-sdk-path'))
              .executable,
          '/usr/bin/xcrun',
        );
        expect(call.arguments, isNot(contains('--toolset')));
        expect(call.arguments, isNot(contains('-resource-dir')));
        expect(call.arguments, isNot(contains('-arch')));
        expect(call.arguments, contains('--disable-local-rpath'));
        expect(call.arguments, isNot(contains(device)));
        expect(call.arguments, isNot(contains(variantSlice)));
        expect(
          call.arguments.where((arg) => arg == slice),
          hasLength(legacy ? 2 : 0),
        );
        expect(call.arguments.sublist(call.arguments.indexOf('-Xlinker')), [
          if (legacy) ...['-Xlinker', '-Xlinker'],
          '-Xlinker',
          '-F/frameworks',
          if (legacy) ...['-Xlinker', '-Xlinker', '-Xlinker', '-F$slice'],
          '--disable-local-rpath',
          for (final value in [
            '-ObjC',
            '-headerpad_max_install_names',
            '-platform_version',
            'ios-simulator',
            '18.0',
            '26.5',
          ]) ...[
            if (legacy) ...['-Xlinker', '-Xlinker'],
            '-Xlinker',
            value,
          ],
          '--product',
          'SimApp',
          for (final value in ['-rpath', '@executable_path/Frameworks']) ...[
            if (legacy) ...['-Xlinker', '-Xlinker'],
            '-Xlinker',
            value,
          ],
        ]);
        expect(call.platformFolders, isNull);
        expect(call.arguments, isNot(contains('--swift-sdk')));
        expect(probes, 1);
      },
    );
  }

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
        final swiftPmBuilder = harness.createSwiftPmBuilder(target);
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

        final snapshotBefore = sortedSourcePaths(pkgRoot);

        final result = await builder.build(
          SwiftProject(
            root: pkgRoot,
            kind: SwiftProjectKind.swiftPackage,
            containerPath: ctx.join(pkgRoot, 'Package.swift'),
            projectConfig: const SwiftProjectConfig(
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
        final platforms = harness.host.environment
            .splitPathList(swiftBuildCall.platformFolders!)
            .first;
        expect(ctx.basename(platforms), 'Platforms');
        expect(ctx.isWithin(harness.sdkBundleDir, platforms), isFalse);
        final sdk = ctx.join(
          platforms,
          'iPhoneOS.platform',
          'Developer',
          'SDKs',
          'iPhoneOS26.5.sdk',
        );
        expect(
          swiftBuildCall.arguments,
          containsAllInOrder([
            '--build-system',
            'swiftbuild',
            '--triple',
            'arm64-apple-ios17.0',
            '--sdk',
            sdk,
          ]),
        );
        expect(swiftBuildCall.arguments, isNot(contains('--swift-sdk')));
        expect(swiftBuildCall.arguments, isNot(contains('-include')));

        final plistXml = File(
          ctx.join(result.outputPath, 'Info.plist'),
        ).readAsStringSync();
        expect(plistXml, startsWith('<?xml'));
        final plist =
            PropertyListSerialization.propertyListWithString(plistXml)
                as Map<Object?, Object?>;
        expect(plist[AppEntitlements.infoPlistKey], {
          'aps-environment': 'production',
        });
      } finally {
        harness.dispose();
      }
    },
  );

  test(
    'builds library extensions via wrapper package in workspace.packages, respects @main vs _NSExtensionMain, copies Package.resolved, embeds Bundle.module and frameworks, and wires ext entitlements',
    () async {
      late final SwiftBuilderFixtureHarness harness;
      harness = SwiftBuilderFixtureHarness.create(
        onSwiftBuild: (args, outDir, scratchDir) {
          if (args.contains('MainWidgetExtWrapper')) {
            final c = harness.paths;
            final bundleDir = Directory(
              c.join(outDir, 'MainWidget_MainWidget.bundle'),
            )..createSync(recursive: true);
            File(
              c.join(bundleDir.path, 'ExtData.txt'),
            ).writeAsStringSync('bundle-resource');
            File(
              c.join(outDir, 'libWidgetDep.dylib'),
            ).writeAsBytesSync(linkableMachODylib());
          }
        },
      );
      final rootDirPath = harness.rootDir.path;
      try {
        final ctx = harness.paths;
        final pkgRoot = ctx.join(rootDirPath, 'ExtWrapperPkg');
        Directory(
          ctx.join(pkgRoot, 'Sources', 'HostApp'),
        ).createSync(recursive: true);
        Directory(
          ctx.join(pkgRoot, 'Sources', 'MainWidget'),
        ).createSync(recursive: true);
        Directory(
          ctx.join(pkgRoot, 'Sources', 'LegacyWidget'),
        ).createSync(recursive: true);

        File(ctx.join(pkgRoot, 'Package.swift')).writeAsStringSync('''
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "ExtWrapperPkg")
''');
        const packageResolvedText = '{"pins": [], "version": 2}\n';
        File(
          ctx.join(pkgRoot, 'Package.resolved'),
        ).writeAsStringSync(packageResolvedText);
        File(
          ctx.join(pkgRoot, 'Sources', 'HostApp', 'App.swift'),
        ).writeAsStringSync('@main struct HostApp { static func main() {} }');
        File(
          ctx.join(pkgRoot, 'Sources', 'MainWidget', 'Widget.swift'),
        ).writeAsStringSync('@main struct MainWidgetExt {}');
        File(
          ctx.join(pkgRoot, 'Sources', 'LegacyWidget', 'Provider.swift'),
        ).writeAsStringSync('final class LegacyPrincipal {}');

        File(ctx.join(pkgRoot, 'App.entitlements')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>aps-environment</key><string>production</string>
</dict></plist>
''');
        File(ctx.join(pkgRoot, 'Widget.entitlements')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.application-groups</key>
  <array><string>group.com.acme.ext</string></array>
</dict></plist>
''');
        File(ctx.join(pkgRoot, 'Widget-Info.plist')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>NSExtension</key>
  <dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict>
</dict></plist>
''');

        const manifest = SwiftPmManifestInfo(
          name: 'ExtWrapperPkg',
          iosDeploymentTarget: '17.0',
          products: [
            SwiftPmProductInfo(
              name: 'HostApp',
              kind: SwiftPmProductKind.executable,
              targets: ['HostApp'],
            ),
            SwiftPmProductInfo(
              name: 'MainWidget',
              kind: SwiftPmProductKind.library,
              libraryKind: SwiftPmLibraryKind.automatic,
              targets: ['MainWidget'],
            ),
            SwiftPmProductInfo(
              name: 'LegacyWidget',
              kind: SwiftPmProductKind.library,
              libraryKind: SwiftPmLibraryKind.automatic,
              targets: ['LegacyWidget'],
            ),
          ],
          targets: [
            SwiftPmTargetInfo(
              name: 'HostApp',
              type: SwiftPmTargetType.executable,
              path: 'Sources/HostApp',
            ),
            SwiftPmTargetInfo(
              name: 'MainWidget',
              type: SwiftPmTargetType.regular,
              path: 'Sources/MainWidget',
            ),
            SwiftPmTargetInfo(
              name: 'LegacyWidget',
              type: SwiftPmTargetType.regular,
              path: 'Sources/LegacyWidget',
            ),
          ],
        );
        const projectConfig = SwiftProjectConfig(
          bundleId: 'com.acme.extwrapper',
          entitlementsPath: 'App.entitlements',
          extensions: [
            SwiftExtensionConfig(
              product: 'MainWidget',
              infoPath: 'Widget-Info.plist',
              entitlementsPath: 'Widget.entitlements',
            ),
            SwiftExtensionConfig(
              product: 'LegacyWidget',
              infoPath: 'Widget-Info.plist',
            ),
          ],
        );

        final target = harness.iphoneTarget();
        final swiftPmBuilder = harness.createSwiftPmBuilder(target);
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
            projectConfig: projectConfig,
            bundleId: 'com.acme.extwrapper',
            appName: 'HostApp',
            iosDeploymentTarget: '17.0',
            manifestInfo: manifest,
          ),
          options: const SwiftBuildOptions(),
        );

        // Wrapper packages created in workspace.packages with copied Package.resolved.
        final workspace = swiftPmBuilder.workspaceFor(
          pkgRoot,
          environment: harness.runner.effectiveEnvironment,
        );
        final mainWrapperResolved = File(
          ctx.join(workspace.packages, 'MainWidget-ext', 'Package.resolved'),
        );
        expect(mainWrapperResolved.existsSync(), isTrue);
        expect(mainWrapperResolved.readAsStringSync(), packageResolvedText);

        // Extension swift build invocations: no double `-Xlinker -Xlinker`,
        // `@main` skips `-e _NSExtensionMain`, legacy includes it.
        final mainBuild = harness.processHandler.invocations.firstWhere(
          (i) => i.arguments.contains('MainWidgetExtWrapper'),
        );
        final legacyBuild = harness.processHandler.invocations.firstWhere(
          (i) => i.arguments.contains('LegacyWidgetExtWrapper'),
        );
        for (final call in [mainBuild, legacyBuild]) {
          expect(call.arguments, contains('-application_extension'));
          expect(call.arguments, contains('@executable_path/../../Frameworks'));
          for (var i = 0; i < call.arguments.length - 1; i++) {
            expect(
              call.arguments[i] == '-Xlinker' &&
                  call.arguments[i + 1] == '-Xlinker',
              isFalse,
            );
          }
        }
        expect(mainBuild.arguments, isNot(contains('_NSExtensionMain')));
        expect(
          mainBuild.arguments,
          isNot(contains('@executable_path/Frameworks')),
        );
        expect(
          legacyBuild.arguments,
          containsAllInOrder([
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            '-e',
            '-Xswiftc',
            '-Xlinker',
            '-Xswiftc',
            '_NSExtensionMain',
          ]),
        );

        // Bundle.module lands in PlugIns/MainWidget.appex/, dylib framework in root Frameworks/.
        final extAppexDir = ctx.join(
          result.outputPath,
          'PlugIns',
          'MainWidget.appex',
        );
        expect(
          File(
            ctx.join(
              extAppexDir,
              'MainWidget_MainWidget.bundle',
              'ExtData.txt',
            ),
          ).existsSync(),
          isTrue,
        );
        expect(
          File(
            ctx.join(
              result.outputPath,
              'Frameworks',
              'WidgetDep.framework',
              'WidgetDep',
            ),
          ).existsSync(),
          isTrue,
        );
        expect(
          Directory(ctx.join(extAppexDir, 'Frameworks')).existsSync(),
          isFalse,
        );

        // Extension XML Info.plist + Mach-O entitlements.
        expect(
          AppExtensionEntitlements(
            fileSystem: harness.host.fileSystem,
            paths: harness.host.paths,
          ).appGroupsOf(extAppexDir),
          ['group.com.acme.ext'],
        );
        expect(
          MachOCodeSignature.embeddedEntitlementsXml(
            File(ctx.join(extAppexDir, 'MainWidget')).readAsBytesSync(),
          ),
          contains('group.com.acme.ext'),
        );
      } finally {
        harness.dispose();
      }
    },
  );

  test(
    'uses packageRoot = dirname(containerPath) for --project SubPkg while keeping build/ and xcross_project.yaml anchored to project.root and copying Package.resolved',
    () async {
      final harness = SwiftBuilderFixtureHarness.create();
      try {
        final ctx = harness.paths;
        final workspaceRoot = ctx.join(harness.rootDir.path, 'mono-root');
        final subPkgRoot = ctx.join(workspaceRoot, 'SubPkg');
        Directory(
          ctx.join(subPkgRoot, 'Sources', 'SubApp'),
        ).createSync(recursive: true);
        File(ctx.join(subPkgRoot, 'Package.swift')).writeAsStringSync('''
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "SubPkg")
''');
        const resolvedContents =
            '{"pins": [{"identity": "dep"}], "version": 2}\n';
        File(
          ctx.join(subPkgRoot, 'Package.resolved'),
        ).writeAsStringSync(resolvedContents);
        File(
          ctx.join(subPkgRoot, 'Sources', 'SubApp', 'App.swift'),
        ).writeAsStringSync('@main struct SubApp {}');

        // Icon, project resources, and storyboard live relative to workspaceRoot (project.root).
        final icon = img.Image(width: 64, height: 64);
        File(
          ctx.join(workspaceRoot, 'AppIcon.png'),
        ).writeAsBytesSync(img.encodePng(icon));
        Directory(
          ctx.join(workspaceRoot, 'PhoneLaunch.storyboardc'),
        ).createSync(recursive: true);
        File(
          ctx.join(workspaceRoot, 'PhoneLaunch.storyboardc', 'Info.plist'),
        ).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict/></plist>
''');
        File(
          ctx.join(workspaceRoot, 'ExtraAsset.txt'),
        ).writeAsStringSync('workspace-resource');
        File(ctx.join(workspaceRoot, 'Info.plist')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>UILaunchStoryboardName~iphone</key>
  <string>PhoneLaunch</string>
</dict></plist>
''');

        const manifest = SwiftPmManifestInfo(
          name: 'SubPkg',
          iosDeploymentTarget: '17.0',
          products: [
            SwiftPmProductInfo(
              name: 'SubApp',
              kind: SwiftPmProductKind.library,
              libraryKind: SwiftPmLibraryKind.automatic,
              targets: ['SubApp'],
            ),
          ],
          targets: [
            SwiftPmTargetInfo(
              name: 'SubApp',
              type: SwiftPmTargetType.regular,
              path: 'Sources/SubApp',
            ),
          ],
        );

        final target = harness.simulatorTarget();
        final swiftPmBuilder = harness.createSwiftPmBuilder(target);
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
            root: workspaceRoot,
            kind: SwiftProjectKind.swiftPackage,
            containerPath: ctx.join(subPkgRoot, 'Package.swift'),
            projectConfig: const SwiftProjectConfig(
              bundleId: 'com.acme.subapp',
              iconPath: 'AppIcon.png',
              infoPath: 'Info.plist',
              resources: ['ExtraAsset.txt', 'PhoneLaunch.storyboardc'],
            ),
            bundleId: 'com.acme.subapp',
            appName: 'SubApp',
            iosDeploymentTarget: '17.0',
            manifestInfo: manifest,
          ),
          options: const SwiftBuildOptions(),
        );

        expect(ctx.isWithin(workspaceRoot, result.outputPath), isTrue);
        expect(ctx.isWithin(subPkgRoot, result.outputPath), isFalse);

        final workspace = swiftPmBuilder.workspaceFor(
          workspaceRoot,
          environment: harness.runner.effectiveEnvironment,
        );
        final wrapperDir = ctx.join(workspace.packages, 'SubApp-app');
        final wrapperManifest = File(
          ctx.join(wrapperDir, 'Package.swift'),
        ).readAsStringSync();
        expect(wrapperManifest, contains(subPkgRoot.replaceAll(r'\', r'\\')));
        final wrapperResolved = File(ctx.join(wrapperDir, 'Package.resolved'));
        expect(wrapperResolved.existsSync(), isTrue);
        expect(wrapperResolved.readAsStringSync(), resolvedContents);
        expect(
          File(ctx.join(result.outputPath, 'ExtraAsset.txt')).existsSync(),
          isTrue,
        );
        final outPlist =
            PropertyListSerialization.propertyListWithString(
                  File(
                    ctx.join(result.outputPath, 'Info.plist'),
                  ).readAsStringSync(),
                )
                as Map<Object?, Object?>;
        expect(outPlist['UILaunchStoryboardName~iphone'], 'PhoneLaunch');
        expect(outPlist.containsKey('UILaunchScreen'), isFalse);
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
