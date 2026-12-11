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
import 'package:xcross/src/shared/flutter/build/internal/runner_binary.dart';
import 'package:xcross/src/shared/flutter/build/ios_native_assets.dart';
import 'package:xcross/src/shared/flutter/build/project_runner.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_artifact_linker.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/flutter/flutter_bundle_assembler.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';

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
              libraryPath: '/plugins/libFlutterPluginsGenerated.dylib',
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
        final swiftCall = invocations.singleWhere((c) => c.label == 'swiftc');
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
      },
    );

    test(
      'XCROSS_RUNNER=project falls back to RunnerShim on compile error and records warning summary',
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
                nativeAssetFrameworks = const [],
                verbose = false,
              }) async {
                shimCalled = true;
                return shimBinary.path;
              },
        );

        final linked = await linker.link(compiledArtifacts());
        expect(shimCalled, isTrue);
        expect(linked.runner.runnerBinary, shimBinary.path);
        expect(linked.runner.sceneDelegateClass, isNull);
        expect(
          logOutput.messages.join('\n'),
          contains('[build.runner_project_failed]'),
        );

        // Assembling the linked artifacts summarizes the link-step warning.
        final bundle = await FlutterBundleAssembler(context).assemble(linked);
        expect(
          File(p.join(bundle, 'Info.plist')).readAsStringSync(),
          contains('<string>SceneDelegate</string>'),
        );
        expect(
          logOutput.messages.join('\n'),
          contains(
            'Build finished with 1 warning: build.runner_project_failed ×1',
          ),
        );
      },
    );

    test(
      'unrecognized XCROSS_RUNNER warns and uses RunnerShim without compiling project sources',
      () async {
        final logOutput = TestLogOutput();
        final runtime = testIPhoneRuntime(
          environment: {
            'XDG_CONFIG_HOME': configRoot.path,
            'XDG_CACHE_HOME': cacheRoot.path,
            'XCROSS_RUNNER': 'native',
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
                nativeAssetFrameworks = const [],
                verbose = false,
              }) async {
                shimCalled = true;
                return '/shim/Runner';
              },
        );

        final linked = await linker.link(compiledArtifacts());
        expect(projectBuilderCalled, isFalse);
        expect(shimCalled, isTrue);
        expect(linked.runner.sceneDelegateClass, isNull);
        expect(
          logOutput.messages.join('\n'),
          contains('[build.runner_mode_unknown]'),
        );
      },
    );
  });
}
