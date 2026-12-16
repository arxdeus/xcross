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
import 'package:xcross/src/shared/flutter/build/flutter_aot_snapshotter.dart';
import 'package:xcross/src/shared/flutter/build/ios_engine_cache.dart';

@internal
final class DartNativeCompiler<T extends PlatformHostInterface> {
  DartNativeCompiler(this.context, this.engine);

  final DartIosBuildContext<T> context;
  final IosEngineCache<T> engine;

  Future<DartIosCompiledArtifacts> compile() async {
    final runtime = context.runtime;
    final bundle = DartNativeBundle(context);
    await runtime.runner.log.logStep(
      'Checking DartNative engine artifacts',
      engine.ensureArtifactsAvailable,
    );
    final aot = await FlutterAotSnapshotter.forEngine(runtime, engine);
    final nativeAssets = await runtime.runner.log.logStep(
      'Compiling DartNative code and assets',
      () => DartIosNativeAssets.forBuild(context, engine).stage(
        outputName: 'xcross-dartnative-assets',
        assemble: (_, assets, {iosSdk, path}) =>
            bundle.assemble(assets, iosSdk: iosSdk, path: path),
      ),
    );
    final assembled = runtime.host.paths.context.dirname(
      nativeAssets.manifestPath,
    );
    final framework = DartAppFramework(
      context,
      engine,
      'xcross-dartnative-${context.options.buildMode.name}',
    );
    // dn filters its generic asset bundle for Android. Re-select iOS assets,
    // retaining the SDK's already subsetted fonts and hook output.
    await framework.build(
      appDill: await bundle.kernel(assembled),
      aot: aot,
      nativeAssets: () async => nativeAssets,
      assetSection: 'dartnative',
      assembledFonts: assembled,
    );
    final pods = await buildDartNativePods(context, engine.flutterXcframework);
    return DartIosCompiledArtifacts(
      appFramework: framework.appFramework,
      nativeAssets: nativeAssets,
      pods: pods,
    );
  }
}
