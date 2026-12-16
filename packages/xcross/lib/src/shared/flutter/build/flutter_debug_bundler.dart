// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/dart_ios/app_framework.dart';
import 'package:xcross/src/shared/flutter/build/flutter_aot_snapshotter.dart';
import 'package:xcross/src/shared/flutter/build/flutter_asset_transformer.dart';
import 'package:xcross/src/shared/flutter/build/icon_tree_shaker.dart';
import 'package:xcross/src/shared/flutter/build/impeller_shader_compiler.dart';
import 'package:xcross/src/shared/flutter/flutter_assets_compiler.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/flutter_kernel_compiler.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';

/// Assembles `App.framework` (debug/JIT mode) for a Flutter iOS app without
/// invoking `xcrun` or `flutter_tools.snapshot assemble`.
///
/// Cross-platform path for hosts where `xcrun` is unavailable.
///
/// Pipeline:
///   1. Download iOS engine artifacts via the engine cache if missing.
///   2. Run `frontend_server` → `app.dill` (Dart kernel for JIT).
///   3. Bundle `flutter_assets/` (kernel blob, snapshot data, manifests).
///   4. Build App stub Mach-O dylib via clang + ld64.lld from PATH.
///   5. Write `App.framework/Info.plist`.
///
@internal
final class FlutterDebugBundler<T extends PlatformHostInterface> {
  FlutterDebugBundler({
    required this.runtime,
    required this.kernel,
    required this.assets,
    required this.projectRoot,
    required this.flutterRoot,
    required this.outputDir,
    required this.deploymentTarget,
    this.assembleAssets,
    this.entrypoint = 'lib/main.dart',
    this.treeShakeIcons = false,
    this.snapshotter,
    this.splitDebugInfo,
    this.obfuscate = false,
  });
  final FlutterBuildRuntime<T> runtime;
  final FlutterKernelCompiler<T> kernel;
  final FlutterAssetsCompiler assets;
  final String projectRoot;
  final String flutterRoot;
  final String outputDir;
  final IosDeploymentTarget deploymentTarget;
  final Future<String> Function()? assembleAssets;

  /// Dart entrypoint to compile (default: `lib/main.dart`).
  final String entrypoint;

  /// Whether icon fonts are subset to the glyphs the app uses.
  final bool treeShakeIcons;

  /// Creates the compiler of the kernel to native code for profile and
  /// release builds; `null` builds the debug (JIT) framework.
  final FlutterAotSnapshotterFactory<T>? snapshotter;

  /// `--split-debug-info` directory for AOT builds.
  final String? splitDebugInfo;

  /// `--obfuscate` for AOT builds.
  final bool obfuscate;

  bool get _precompiled => snapshotter != null;
  Future<String> build() async {
    final engineCache = runtime.engineCache(
      flutterRoot,
      mode: kernel.buildMode,
    );
    await runtime.runner.log.logStep(
      'Fetching Flutter engine artifacts',
      engineCache.ensureArtifactsAvailable,
    );

    final aot = await snapshotter?.call(engineCache);
    final framework = DartAppFramework(runtime, deploymentTarget, outputDir);
    await framework.prepare();
    final assetsDir = framework.assetsDir;
    final appDill = await kernel.compile(engineCache);
    final pubspec = runtime.pubspecs.loadSync(projectRoot);
    if (treeShakeIcons) await engineCache.ensureFontSubsetAvailable();

    await runtime.runner.log.logStep(
      'Bundling assets',
      () => assets.bundle(
        assetsDir: assetsDir,
        appDill: appDill,
        vmSnapshotData: engineCache.vmSnapshotData,
        isolateSnapshotData: engineCache.isolateSnapshotData,
        pubspec: pubspec,
        transformer: FlutterAssetTransformer(
          runner: runtime.runner,
          dart: engineCache.dart,
          buildMode: kernel.buildMode,
          projectRoot: projectRoot,
          assembleAssets: assembleAssets,
        ),
        shaders: ImpellerShaderCompiler(
          runner: runtime.runner,
          impellerc: engineCache.impellerc,
          shaderLib: engineCache.shaderLib,
        ),
        icons: treeShakeIcons
            ? IconTreeShaker(
                runner: runtime.runner,
                dart: engineCache.dart,
                constFinder: engineCache.constFinder,
                fontSubset: engineCache.fontSubset,
                recordedUsesPath: kernel.recordedUsesPath(engineCache, appDill),
              )
            : null,
        precompiled: _precompiled,
      ),
    );

    await framework.finish(
      appDill: appDill,
      minimumOs:
          engineCache.engineMinimumOsVersion ??
          FlutterAotSnapshotter.fallbackMinimumOsVersion,
      aot: aot,
      obfuscate: obfuscate,
      splitDebugInfo: splitDebugInfo,
    );
    return framework.appFramework;
  }
}
