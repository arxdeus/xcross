// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@TestOn('!windows')
library;

import 'dart:io';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:darwin_sdk_kit/shared/tbd/tbd_bundle_patch.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/cocoapods/pod_products.dart';
import 'package:xcross/src/shared/flutter/build/bundle_entitlements.dart';
import 'package:xcross/src/shared/flutter/build/internal/runner_binary.dart';
import 'package:xcross/src/shared/flutter/build/ios_native_assets.dart';
import 'package:xcross/src/shared/flutter/build/plugin_registration.dart';
import 'package:xcross/src/shared/flutter/build/project_runner.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_artifact_linker.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/flutter/flutter_bundle_assembler.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';

import '../../apple/support/flutter_main_storyboard.dart';
import '../../log_fixture.dart';
import '../flutter_test_runtime.dart';

/// Creates a minimal valid Darwin SDK bundle under [configRoot] so
/// `DarwinSdkRepository.current()` succeeds without touching host state.
Directory _createFakeDarwinSdk(Directory configRoot) {
  final bundle = Directory(
    p.join(
      configRoot.path,
      'xcross',
      'swift-sdks',
      'xcross-darwin.artifactbundle',
    ),
  )..createSync(recursive: true);
  for (final name in ['info.json', 'swift-sdk.json', 'toolset.json']) {
    File(p.join(bundle.path, name)).writeAsStringSync('{}');
  }
  File(p.join(bundle.path, TbdBundlePatch.stampName)).writeAsStringSync('ok');
  Directory(
    p.join(
      bundle.path,
      'Developer',
      'Platforms',
      'iPhoneOS.platform',
      'Developer',
      'SDKs',
      'iPhoneOS18.5.sdk',
      'System',
      'Library',
      'Frameworks',
    ),
  ).createSync(recursive: true);
  for (final root in ['Toolchains', 'Runtimes']) {
    File(
        p.joinAll([
          bundle.path,
          'Developer',
          root,
          'XcodeDefault.xctoolchain',
          'usr',
          if (root == 'Toolchains') ...['lib', 'swift', 'iphoneos'] else 'bin',
          'layouts-arm64.yaml',
        ]),
      )
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('layout: ok\n');
  }
  return bundle;
}

void main() {
  test(
    'Info.plist scene delegate follows the runner kind without mutable assembler state',
    () async {
      final project = Directory.systemTemp.createTempSync(
        'xcross_runner_plist_',
      );
      addTearDown(() => project.deleteSync(recursive: true));
      File(
        p.join(project.path, 'pubspec.yaml'),
      ).writeAsStringSync('name: fixture\n');
      final app = Directory(p.join(project.path, 'App.framework'))
        ..createSync();
      File(p.join(app.path, 'App')).writeAsStringSync('kernel');
      final engine = Directory(p.join(project.path, 'Flutter.xcframework'));
      final framework = Directory(
        p.join(engine.path, 'ios-arm64', 'Flutter.framework'),
      )..createSync(recursive: true);
      File(p.join(framework.path, 'Flutter')).writeAsStringSync('engine');
      final runner = File(p.join(project.path, 'Runner'))
        ..writeAsStringSync('runner');
      final runtime = testIPhoneRuntime();
      final context = FlutterBuildContext(
        request: FlutterBuildRequest(
          runtime: runtime,
          projectRoot: project.path,
          bundleId: 'com.example.fixture',
          options: const FlutterBuildOptions(pub: false),
        ),
        flutterRoot: '/unused',
      );
      final assembler = FlutterBundleAssembler(context);

      Future<String> plistFor(String? sceneDelegateClass) async {
        final bundle = await assembler.assemble(
          FlutterLinkedArtifacts(
            compiled: FlutterCompiledArtifacts(
              appFramework: app.path,
              nativeAssets: const IosNativeAssetsBuildResult(
                manifestPath: '/unused',
                frameworks: [],
              ),
            ),
            runner: RunnerBinary(
              xcframework: engine.path,
              runnerBinary: runner.path,
              sdkName: runtime.target.buildPlatform.sdkName,
              sceneDelegateClass: sceneDelegateClass,
            ),
            extensions: const [],
          ),
        );
        return File(p.join(bundle, 'Info.plist')).readAsStringSync();
      }

      final fromProject = await plistFor(
        ProjectRunnerBuilder.sceneDelegateClass,
      );
      expect(fromProject, contains('<string>XcrossSceneDelegate</string>'));
      expect(fromProject, isNot(contains('<string>SceneDelegate</string>')));

      final shim = await plistFor(null);
      expect(shim, contains('<string>SceneDelegate</string>'));
      expect(shim, isNot(contains('XcrossSceneDelegate')));
    },
  );

  group('FlutterArtifactLinker project runner wiring and fallback', () {
    late Directory tempRoot;
    late Directory project;
    late Directory configRoot;
    late Directory cacheRoot;
    late Directory flutterRoot;
    late Directory appFramework;

    setUp(() {
      tempRoot = Directory.systemTemp.createTempSync('xcross_linker_runner_');
      project = Directory(p.join(tempRoot.path, 'app'))..createSync();
      configRoot = Directory(p.join(tempRoot.path, 'config'))..createSync();
      cacheRoot = Directory(p.join(tempRoot.path, 'cache'))..createSync();
      flutterRoot = Directory(p.join(tempRoot.path, 'flutter'))..createSync();
      _createFakeDarwinSdk(configRoot);

      File(
        p.join(project.path, 'pubspec.yaml'),
      ).writeAsStringSync('name: fixture\n');
      File(p.join(project.path, 'ios', 'Runner', 'AppDelegate.swift'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          'import Flutter\n'
          'import UIKit\n'
          '@main class AppDelegate: FlutterAppDelegate {}\n',
        );
      appFramework = Directory(p.join(tempRoot.path, 'App.framework'))
        ..createSync();
      File(p.join(appFramework.path, 'App')).writeAsStringSync('kernel');
      for (final modeDir in ['ios', 'ios-release']) {
        final engineFramework = Directory(
          p.join(
            cacheRoot.path,
            'xcross',
            'flutter-engine',
            'abc123',
            'artifacts',
            'engine',
            modeDir,
            'Flutter.xcframework',
            'ios-arm64',
            'Flutter.framework',
          ),
        )..createSync(recursive: true);
        File(
          p.join(engineFramework.path, 'Flutter'),
        ).writeAsStringSync('engine');
      }
      File(p.join(flutterRoot.path, 'bin', 'internal', 'engine.version'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('abc123\n');
    });

    tearDown(() => tempRoot.deleteSync(recursive: true));

    FlutterCompiledArtifacts compiledArtifacts({SwiftPmBuildResult? plugins}) =>
        FlutterCompiledArtifacts(
          appFramework: appFramework.path,
          nativeAssets: const IosNativeAssetsBuildResult(
            manifestPath: '/unused',
            frameworks: [],
          ),
          plugins: plugins,
        );

    for (final mode in [FlutterBuildMode.debug, FlutterBuildMode.release]) {
      test(
        'DartNative $mode keeps project lifecycle and pod FFI symbols',
        () async {
          final runtime = testIPhoneRuntime(
            environment: {
              'XDG_CONFIG_HOME': configRoot.path,
              'XDG_CACHE_HOME': cacheRoot.path,
              'XCROSS_RUNNER': 'shim',
            },
          );
          final runner = p.join(project.path, 'ios', 'Runner');
          for (final name in ['AppDelegate', 'SceneDelegate']) {
            File(p.join(runner, '$name.swift')).writeAsStringSync(
              'import UIKit\nimport dartnative_ios\n'
              '${name == 'AppDelegate' ? '@main' : ''}\n'
              '@objc class $name: DartNative$name {}\n',
            );
          }
          File(p.join(runner, 'Info.plist')).writeAsStringSync(r'''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleShortVersionString</key><string>$(DN_BUILD_NAME)</string>
<key>CFBundleVersion</key><string>$(DN_BUILD_NUMBER)</string>
<key>CustomVersion</key><string>$(DN_BUILD_NAME)+$(DN_BUILD_NUMBER)</string>
<key>UIApplicationSceneManifest</key><dict>
<key>UISceneConfigurations</key><dict>
<key>UIWindowSceneSessionRoleApplication</key><array><dict>
<key>UISceneConfigurationName</key><string>Default Configuration</string>
<key>UISceneDelegateClassName</key><string>$(PRODUCT_MODULE_NAME).SceneDelegate</string>
</dict></array></dict></dict></dict></plist>''');
          final context = FlutterBuildContext(
            dartNative: true,
            request: FlutterBuildRequest(
              runtime: runtime,
              projectRoot: project.path,
              bundleId: 'com.example.fixture',
              options: FlutterBuildOptions(
                pub: false,
                buildMode: mode,
                buildName: '2.3.4',
                buildNumber: '17',
              ),
            ),
            flutterRoot: flutterRoot.path,
          );
          final calls = <List<String>>[];
          final linker = FlutterArtifactLinker(
            context,
            projectRunnerBuilder: ProjectRunnerBuilder.withSeams(
              runtime,
              resolveClang: (_) async => '/bin/clang',
              resolveLd64Lld: () async => '/bin/ld64.lld',
              locateSwiftc: () async => '/bin/swiftc',
              extractSymbols: (_, _) async => true,
              locateStrip: () async => '/bin/llvm-strip',
              runChecked: (_, args, {required label}) async {
                calls.add(args);
                final output = args.indexOf('-o');
                if (output >= 0) {
                  File(args[output + 1])
                    ..parent.createSync(recursive: true)
                    ..writeAsStringSync('runner-bin');
                }
              },
            ),
          );
          final compiled = FlutterCompiledArtifacts(
            appFramework: appFramework.path,
            nativeAssets: compiledArtifacts().nativeAssets,
            pods: const FlutterPodArtifacts(
              products: PodProducts(
                libraries: ['/pods/libExtras.a'],
                modulesDir: '/pods/modules',
                frameworkPaths: ['/pods/frameworks'],
                linkFlags: ['-framework', 'dartnative_ios'],
              ),
              registrant: null,
              registration: PluginRegistration.empty,
              bundles: [],
              resources: [],
            ),
          );
          final linked = await linker.link(compiled);
          expect(linked.runner.sceneDelegateClass, isNull);
          final args = calls.expand((call) => call).toList();
          for (final name in ['AppDelegate.swift', 'SceneDelegate.swift']) {
            expect(args, contains(p.join(runner, name)));
          }
          expect(args.join(' '), isNot(contains('XcrossRunnerSupport')));
          expect(args, isNot(contains('-dead_strip')));
          final swift = calls.firstWhere(
            (call) => call.contains(p.join(runner, 'AppDelegate.swift')),
          );
          expect(swift, containsAll(['/pods/frameworks', '/pods/modules']));
          final link = calls.singleWhere(
            (call) => call.contains('/pods/libExtras.a'),
          );
          expect(link, containsAll(['/pods/frameworks', 'dartnative_ios']));
          if (mode == FlutterBuildMode.debug) {
            final bundle = await FlutterBundleAssembler(
              context,
            ).assemble(linked);
            final plist = File(p.join(bundle, 'Info.plist')).readAsStringSync();
            expect(plist, contains('<string>Runner.SceneDelegate</string>'));
            expect(plist, contains('<string>Default Configuration</string>'));
            expect(plist, contains('<string>2.3.4+17</string>'));
            expect(plist, isNot(contains('XcrossSceneDelegate')));
          }
          for (final name in ['AppDelegate.swift', 'SceneDelegate.swift']) {
            File(p.join(runner, name)).deleteSync();
          }
          await expectLater(
            linker.link(compiled),
            throwsA(
              isA<FlutterBuildError>().having(
                (e) => e.toString(),
                'message',
                contains('DartNative requires Runner'),
              ),
            ),
          );
        },
      );
    }

    test(
      'XCROSS_RUNNER=project uses ProjectRunnerBuilder and forwards plugin flags and buildMode',
      () async {
        final logOutput = TestLogOutput();
        final runtime = testIPhoneRuntime(
          environment: {
            'XDG_CONFIG_HOME': configRoot.path,
            'XDG_CACHE_HOME': cacheRoot.path,
            'XCROSS_RUNNER': 'project',
          },
          log: Log(output: logOutput),
        );
        final context = FlutterBuildContext(
          request: FlutterBuildRequest(
            runtime: runtime,
            projectRoot: project.path,
            bundleId: 'com.example.fixture',
            options: const FlutterBuildOptions(
              pub: false,
              buildMode: FlutterBuildMode.release,
            ),
          ),
          flutterRoot: flutterRoot.path,
        );

        final invocations = <({String label, List<String> args})>[];
        var shimCalled = false;
        final linker = FlutterArtifactLinker(
          context,
          projectRunnerBuilder: ProjectRunnerBuilder.withSeams(
            runtime,
            resolveClang: (_) async => '/bin/clang',
            resolveLd64Lld: () async => '/bin/ld64.lld',
            locateSwiftc: () async => '/bin/swiftc',
            extractSymbols: (binary, dsym) async {
              expect(File(binary).readAsStringSync(), 'runner-bin');
              invocations.add((label: 'dsymutil', args: [binary, dsym]));
              Directory(dsym).createSync();
              return true;
            },
            locateStrip: () async => '/bin/llvm-strip',
            runChecked: (executable, arguments, {required label}) async {
              invocations.add((label: label, args: arguments));
              final outIndex = arguments.indexOf('-o');
              if (outIndex >= 0 && outIndex + 1 < arguments.length) {
                File(arguments[outIndex + 1])
                  ..parent.createSync(recursive: true)
                  ..writeAsStringSync('runner-bin');
              }
            },
          ),
          buildRunnerShim:
              ({
                required projectRoot,
                required sdk,
                required flutterXcframework,
                required outputDir,
                required deploymentTarget,
                pluginsLibrary,
                pluginLinkArguments = const [],
                nativeAssetFrameworks = const [],
                verbose = false,
              }) async {
                shimCalled = true;
                return '/unused/shim';
              },
        );

        final linked = await linker.link(
          compiledArtifacts(
            plugins: const SwiftPmBuildResult(
              libraryPath: '/plugins/libFlutterPluginsGenerated.a',
              staticLinkArguments: ['-framework', 'CoreMotion', '-lsqlite3'],
              dylibPaths: [],
              modulesDir: '/plugins/Modules',
              frameworkPaths: ['/plugins/debug/BinaryPlugin.framework'],
              moduleMapFiles: ['/plugins/binary.modulemap'],
            ),
          ),
        );

        expect(shimCalled, isFalse);
        expect(
          linked.runner.sceneDelegateClass,
          ProjectRunnerBuilder.sceneDelegateClass,
        );
        expect(File(linked.runner.runnerBinary).existsSync(), isTrue);
        final binary = linked.runner.runnerBinary;
        final dsym = p.join(
          runtime.policy.outputDirectory(project.path),
          'fixture.app.dSYM',
        );
        expect(invocations[invocations.length - 2].args, [binary, dsym]);
        expect(invocations.last.label, 'llvm-strip');
        expect(invocations.last.args, ['-S', binary, '-o', binary]);
        final swiftCall = invocations.singleWhere(
          (c) =>
              c.args.contains('-c') && c.args.any((a) => a.endsWith('.swift')),
        );
        final object = p.join(p.dirname(binary), 'obj', 'swift_AppDelegate.o');
        expect(swiftCall.args, containsAllInOrder(['-o', object]));
        expect(swiftCall.args, containsAll(['-O', '-g']));
        final link = invocations.singleWhere((c) => c.label == 'swiftc');
        expect(
          link.args,
          containsAllInOrder([
            '-use-ld=/bin/ld64.lld',
            '-Xlinker',
            '-rpath',
            '-Xlinker',
            '@executable_path/Frameworks',
            object,
          ]),
        );
        expect(link.args.any((a) => a.endsWith('.swift')), isFalse);
        expect(swiftCall.args, containsAllInOrder(['-F', '/plugins/debug']));
        expect(
          swiftCall.args,
          containsAllInOrder([
            '-Xcc',
            '-fmodule-map-file=/plugins/binary.modulemap',
          ]),
        );
        // Release build omits DEBUG defines.
        expect(swiftCall.args, isNot(contains('-DDEBUG=1')));
        expect(
          link.args,
          containsAll([
            '-dead_strip',
            '-ObjC',
            '/plugins/libFlutterPluginsGenerated.a',
            '-lsqlite3',
          ]),
        );
        expect(link.args, containsAllInOrder(['-framework', 'CoreMotion']));

        File(p.join(project.path, 'ios', 'Runner.xcodeproj', 'project.pbxproj'))
          ..createSync(recursive: true)
          ..writeAsStringSync('''
        {
          archiveVersion = 1; objectVersion = 54; objects = {
            AA01 = { isa = PBXNativeTarget; buildConfigurationList = BB01; name = Runner; productType = "com.apple.product-type.application"; };
            BB01 = { isa = XCConfigurationList; buildConfigurations = (CC01,); };
            CC01 = { isa = XCBuildConfiguration; name = Release; buildSettings = { DEAD_CODE_STRIPPING = NO; }; };
            DD01 = { isa = PBXProject; targets = (AA01,); };
          }; rootObject = DD01;
        }''');
        invocations.clear();
        const archive = '/plugins/libFlutterPluginsGenerated.a';
        await linker.link(
          compiledArtifacts(
            plugins: const SwiftPmBuildResult(
              libraryPath: archive,
              modulesDir: '/plugins/Modules',
              staticLinkArguments: ['-no_fixup_chains'],
              dylibPaths: [],
            ),
          ),
        );
        final relink = invocations.singleWhere((c) => c.label == 'swiftc').args;
        expect(link.args, isNot(contains('-runtime-compatibility-version')));
        expect(
          relink,
          containsAllInOrder([
            '-runtime-compatibility-version',
            'none',
            '-lSystem',
          ]),
        );
        expect(relink, isNot(contains('-dead_strip')));
        expect(relink, isNot(contains('-ObjC')));
        expect(
          relink,
          containsAllInOrder(['-Xlinker', '-force_load', '-Xlinker', archive]),
        );
        expect(relink.where((a) => a == archive), hasLength(1));
        invocations.clear();
        await linker.link(
          compiledArtifacts(
            plugins: const SwiftPmBuildResult(
              libraryPath: archive,
              modulesDir: '/plugins/Modules',
              staticLinkArguments: [
                '-lc++',
                '-lPlugin',
                '-lShared',
                '-no_fixup_chains',
              ],
              dynamicProducts: [
                SwiftPmDynamicProduct(
                  libraryPath: '/plugins/libPlugin.dylib',
                  packageIdentity: 'plugin',
                ),
                SwiftPmDynamicProduct(
                  libraryPath: '/plugins/libShared.dylib',
                  packageIdentity: 'shared',
                  promoted: true,
                ),
              ],
              dylibPaths: [],
            ),
          ),
        );
        final ordered = invocations
            .singleWhere((c) => c.label == 'swiftc')
            .args;
        expect(
          ordered,
          containsAllInOrder([
            '-lc++',
            '-lShared',
            '-lPlugin',
            '-framework',
            'Foundation',
            '-lobjc',
            '-lSystem',
            '-force_load',
            archive,
          ]),
        );
        for (final flag in ['-lc++', '-lShared', '-lPlugin', '-lSystem']) {
          expect(ordered.where((arg) => arg == flag), hasLength(1));
        }
        expect(relink, contains('-no_fixup_chains'));
        expect(
          invocations.any((c) => c.args.contains('-fvisibility=hidden')),
          isTrue,
        );
      },
    );

    test(
      'default Runner preserves compiled Main and the project scene',
      () async {
        final runner = p.join(project.path, 'ios', 'Runner');
        final main = File(p.join(runner, 'Base.lproj', 'Main.storyboard'))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(flutterMainStoryboard);
        File(p.join(runner, 'Info.plist')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>UIMainStoryboardFile</key><string>Main</string>
<key>UIApplicationSceneManifest</key><dict>
<key>UISceneConfigurations</key><dict>
<key>UIWindowSceneSessionRoleApplication</key><array><dict>
<key>UISceneDelegateClassName</key><string>FlutterSceneDelegate</string>
<key>UISceneStoryboardFile</key><string>Main</string>
</dict></array></dict></dict></dict></plist>''');
        final runtime = testIPhoneRuntime(
          environment: {
            'XDG_CONFIG_HOME': configRoot.path,
            'XDG_CACHE_HOME': cacheRoot.path,
          },
        );
        final context = FlutterBuildContext(
          request: FlutterBuildRequest(
            runtime: runtime,
            projectRoot: project.path,
            bundleId: 'com.example.fixture',
            options: const FlutterBuildOptions(
              pub: false,
              buildMode: FlutterBuildMode.release,
            ),
          ),
          flutterRoot: flutterRoot.path,
        );
        final linker = FlutterArtifactLinker(
          context,
          projectRunnerBuilder: ProjectRunnerBuilder.withSeams(
            runtime,
            resolveClang: (_) async => '/bin/clang',
            resolveLd64Lld: () async => '/bin/ld64.lld',
            locateSwiftc: () async => '/bin/swiftc',
            extractSymbols: (_, _) async => false,
            locateStrip: () async => '/bin/llvm-strip',
            runChecked: (_, args, {required label}) async {
              File(args[args.indexOf('-o') + 1])
                ..parent.createSync(recursive: true)
                ..writeAsStringSync('runner-bin');
            },
          ),
        );
        final linked = await linker.link(compiledArtifacts());
        expect(linked.runner.mainStoryboard, isNotNull);
        final bundle = await FlutterBundleAssembler(context).assemble(linked);
        final plist = BundleEntitlements.parsePlist(
          File(p.join(bundle, 'Info.plist')).readAsBytesSync(),
        ).toString();
        expect(plist, contains('FlutterSceneDelegate'));
        expect(plist, isNot(contains('XcrossSceneDelegate')));
        expect(plist, contains('UIMainStoryboardFile'));
        expect(plist, contains('UISceneStoryboardFile'));
        expect(
          Directory(
            p.join(bundle, 'Base.lproj', 'Main.storyboardc'),
          ).listSync(),
          hasLength(3),
        );
        main.writeAsStringSync('<unsupported/>');
        final unsupported = await linker.link(compiledArtifacts());
        expect(unsupported.runner.mainStoryboard, isNull);
        expect(
          unsupported.runner.sceneDelegateClass,
          ProjectRunnerBuilder.sceneDelegateClass,
        );
      },
    );

    test(
      'default propagates compiler failures without invoking RunnerShim',
      () async {
        final logOutput = TestLogOutput();
        final runtime = testIPhoneRuntime(
          environment: {
            'XDG_CONFIG_HOME': configRoot.path,
            'XDG_CACHE_HOME': cacheRoot.path,
          },
          log: Log(output: logOutput),
        );
        final context = FlutterBuildContext(
          request: FlutterBuildRequest(
            runtime: runtime,
            projectRoot: project.path,
            bundleId: 'com.example.fixture',
            options: const FlutterBuildOptions(pub: false),
          ),
          flutterRoot: flutterRoot.path,
        );

        final shimBinary = File(p.join(tempRoot.path, 'ShimRunner'))
          ..writeAsStringSync('shim');
        var shimCalled = false;
        final linker = FlutterArtifactLinker(
          context,
          projectRunnerBuilder: ProjectRunnerBuilder.withSeams(
            runtime,
            resolveClang: (_) async => '/bin/clang',
            resolveLd64Lld: () async => '/bin/ld64.lld',
            locateSwiftc: () async => '/bin/swiftc',
            runChecked: (executable, arguments, {required label}) async {
              if (label == 'swiftc') {
                throw FlutterBuildError(
                  "AppDelegate.swift:3:1: error: cannot find 'Foo' in scope",
                );
              }
            },
          ),
          buildRunnerShim:
              ({
                required projectRoot,
                required sdk,
                required flutterXcframework,
                required outputDir,
                required deploymentTarget,
                pluginsLibrary,
                pluginLinkArguments = const [],
                nativeAssetFrameworks = const [],
                verbose = false,
              }) async {
                shimCalled = true;
                return shimBinary.path;
              },
        );

        await expectLater(
          linker.link(compiledArtifacts()),
          throwsA(
            isA<FlutterBuildError>().having(
              (e) => e.message,
              'message',
              contains("cannot find 'Foo'"),
            ),
          ),
        );
        expect(shimCalled, isFalse);
      },
    );

    test(
      'explicit shim uses RunnerShim without compiling project sources',
      () async {
        final logOutput = TestLogOutput();
        final runtime = testIPhoneRuntime(
          environment: {
            'XDG_CONFIG_HOME': configRoot.path,
            'XDG_CACHE_HOME': cacheRoot.path,
            'XCROSS_RUNNER': 'shim',
          },
          log: Log(output: logOutput),
        );
        final context = FlutterBuildContext(
          request: FlutterBuildRequest(
            runtime: runtime,
            projectRoot: project.path,
            bundleId: 'com.example.fixture',
            options: const FlutterBuildOptions(pub: false),
          ),
          flutterRoot: flutterRoot.path,
        );

        final stale = Directory(
          p.join(
            runtime.policy.outputDirectory(project.path),
            'fixture.app.dSYM',
          ),
        )..createSync(recursive: true);
        var projectBuilderCalled = false;
        var shimCalled = false;
        final linker = FlutterArtifactLinker(
          context,
          projectRunnerBuilder: ProjectRunnerBuilder.withSeams(
            runtime,
            resolveClang: (_) async {
              projectBuilderCalled = true;
              return '/bin/clang';
            },
            runChecked: (_, _, {required label}) async {
              projectBuilderCalled = true;
            },
          ),
          buildRunnerShim:
              ({
                required projectRoot,
                required sdk,
                required flutterXcframework,
                required outputDir,
                required deploymentTarget,
                pluginsLibrary,
                pluginLinkArguments = const [],
                nativeAssetFrameworks = const [],
                verbose = false,
              }) async {
                shimCalled = true;
                return '/shim/Runner';
              },
        );

        final linked = await linker.link(compiledArtifacts());
        expect(projectBuilderCalled, isFalse);
        expect(stale.existsSync(), isFalse);
        expect(shimCalled, isTrue);
        expect(linked.runner.sceneDelegateClass, isNull);
        expect(
          logOutput.messages.join('\n'),
          isNot(contains('[build.runner_mode_unknown]')),
        );
      },
    );
  });
}
