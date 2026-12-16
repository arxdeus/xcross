// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/dart_ios/app_framework.dart';
import 'package:xcross/src/shared/dart_ios/build_model.dart';
import 'package:xcross/src/shared/dart_ios/native_assets.dart';
import 'package:xcross/src/shared/dartnative/dartnative_bundle.dart';
import 'package:xcross/src/shared/dartnative/dartnative_pods.dart';
import 'package:xcross/src/shared/dartnative/dartnative_sdk.dart';
import 'package:xcross/src/shared/flutter/build/flutter_aot_snapshotter.dart';
import 'package:xcross/src/shared/flutter/build/flutter_asset_transformer.dart';
import 'package:xcross/src/shared/flutter/build/impeller_shader_compiler.dart';
import 'package:xcross/src/shared/flutter/flutter_assets_compiler.dart';

@internal
final class DartNativeCompiler<T extends PlatformHostInterface> {
  DartNativeCompiler(this.context, this.sdk);

  final DartIosBuildContext<T> context;
  final DartNativeSdk<T> sdk;

  Future<DartIosCompiledArtifacts> compile() async {
    final engine = sdk.engineCache;
    final runtime = context.runtime;
    final options = context.options;
    final paths = runtime.host.paths.context;
    final bundle = DartNativeBundle(context);
    await runtime.runner.log.logStep(
      'Checking DartNative engine artifacts',
      engine.ensureArtifactsAvailable,
    );
    final minimumOs =
        engine.engineMinimumOsVersion ??
        FlutterAotSnapshotter.fallbackMinimumOsVersion;
    final aot = options.buildMode.isPrecompiled
        ? FlutterAotSnapshotter(
            runtime: runtime,
            compiler: await sdk.aotCompiler(),
            minimumOsVersion: minimumOs,
          )
        : null;
    final nativeAssets = await runtime.runner.log.logStep(
      'Compiling DartNative code and assets',
      () =>
          DartIosNativeAssets(
            nativeAssetFrameworks: runtime.nativeAssetFrameworks,
            hooks: runtime.nativeAssetHooks,
            runner: runtime.runner,
            tools: runtime.nativeTools,
            engineCache: engine,
            renderer: runtime.toolShimRenderer,
            projectRoot: context.projectRoot,
            deploymentTarget: context.deploymentTarget,
            debugSymbols: runtime.debugSymbols,
          ).stage(
            outputName: 'xcross-dartnative-assets',
            assemble: (_, assets, {iosSdk, path}) =>
                bundle.assemble(assets, iosSdk: iosSdk, path: path),
          ),
    );
    final assembled = paths.dirname(nativeAssets.manifestPath);
    final appDill = await bundle.kernel(assembled);
    final framework = DartAppFramework(
      runtime,
      context.deploymentTarget,
      runtime.policy.buildDirectory(
        context.projectRoot,
        'xcross-dartnative-${options.buildMode.name}',
      ),
    );
    await framework.prepare();
    await _bundleAssets(
      framework.assetsDir,
      appDill,
      nativeAssets.manifestPath,
    );
    await framework.finish(
      appDill: appDill,
      minimumOs: minimumOs,
      aot: aot,
      obfuscate: options.obfuscate,
      splitDebugInfo: options.splitDebugInfo,
    );
    final pods = await buildDartNativePods(context, engine.flutterXcframework);
    return DartIosCompiledArtifacts(
      appFramework: framework.appFramework,
      nativeAssets: nativeAssets,
      pods: pods,
    );
  }

  // dn's generic bundle target filters assets for Android. Select the iOS
  // assets again, retaining fonts already subset by the SDK and hook outputs.
  Future<void> _bundleAssets(
    String assetsDir,
    String appDill,
    String manifest,
  ) async {
    final runtime = context.runtime;
    final options = context.options;
    final engine = sdk.engineCache;
    final paths = runtime.host.paths.context;
    final assembled = paths.dirname(manifest);
    final assets = FlutterAssetsCompiler(
      paths: paths,
      fileSystem: runtime.host.fileSystem,
      projectRoot: context.projectRoot,
      flutterRoot: context.flutterRoot,
      flavor: options.flavor,
      assetSection: 'dartnative',
      assembledFonts: assembled,
    );
    await runtime.runner.log.logStep(
      'Bundling iOS assets',
      () => assets.bundle(
        assetsDir: assetsDir,
        appDill: appDill,
        vmSnapshotData: engine.vmSnapshotData,
        isolateSnapshotData: engine.isolateSnapshotData,
        pubspec: runtime.pubspecs.loadSync(
          context.projectRoot,
          assetSection: 'dartnative',
        ),
        transformer: FlutterAssetTransformer(
          runner: runtime.runner,
          dart: engine.dart,
          buildMode: options.buildMode,
          projectRoot: context.projectRoot,
          assembleAssets: () async => assembled,
        ),
        shaders: ImpellerShaderCompiler(
          runner: runtime.runner,
          impellerc: engine.impellerc,
          shaderLib: engine.shaderLib,
        ),
        precompiled: options.buildMode.isPrecompiled,
      ),
    );
    runtime.notices.copy(
      sourceFlutterAssetsDirectory: assembled,
      destinationFlutterAssetsDirectory: assetsDir,
    );
    await runtime.host.fileSystem
        .file(manifest)
        .copy(paths.join(assetsDir, 'NativeAssetsManifest.json'));
  }
}
