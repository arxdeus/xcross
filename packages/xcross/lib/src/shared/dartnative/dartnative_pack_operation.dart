// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/dart_ios/build_model.dart';
import 'package:xcross/src/shared/dartnative/dartnative_bundle_assembler.dart';
import 'package:xcross/src/shared/dartnative/dartnative_compiler.dart';
import 'package:xcross/src/shared/dartnative/dartnative_engine.dart';
import 'package:xcross/src/shared/dartnative/dartnative_linker.dart';
import 'package:xcross/src/shared/dartnative/dartnative_project_resolver.dart';
import 'package:xcross/src/shared/flutter/build/xcode_configuration.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/models/pack_result.dart';

/// The DartNative SDK owns the Dart build. xcross owns native compilation,
/// linking and publishing the finished iOS bundle.
@internal
abstract final class DartNativePackOperation {
  static DartIosBuildRequest<T>
  resolveRequest<T extends PlatformHostInterface>({
    required FlutterBuildRuntime<T> runtime,
    required FlutterBuildOptions options,
    required String projectRoot,
  }) {
    options.validate(
      supportsPrecompiledModes: runtime.policy.supportsPrecompiledModes,
    );
    final manifest = runtime.pubspecs.loadSync(
      projectRoot,
      assetSection: 'dartnative',
    );
    final fallback = manifest.defaultFlavor;
    final effective = options.flavor == null && fallback != null
        ? options.withFlavor(fallback)
        : options;
    final bundleId = runtime.bundleIds.resolve(
      projectRoot,
      baseConfiguration: xcodeBaseConfiguration(options.buildMode),
      flavor: effective.flavor,
    );
    return DartIosBuildRequest(
      runtime: runtime,
      projectRoot: projectRoot,
      bundleId: bundleId,
      options: effective,
      projectManifest: manifest,
    );
  }

  static Future<PackResult> pack<T extends PlatformHostInterface>({
    required FlutterBuildRuntime<T> runtime,
    required FlutterBuildOptions options,
    required String projectRoot,
  }) async {
    final request = resolveRequest(
      runtime: runtime,
      options: options,
      projectRoot: projectRoot,
    );
    runtime.runner.log.logInfo('Version', request.versions.describe());
    final context = await DartNativeProjectResolver<T>().resolve(request);
    final engine = dartNativeEngine(
      runtime,
      context.flutterRoot,
      options.buildMode,
    );
    final xcframework = await runtime.runner.log.logStep(
      'Checking DartNative engine artifacts',
      () => prepareDartNativeEngine(runtime, engine, projectRoot),
    );
    final compiler = DartNativeCompiler(context, engine);
    final compiled = await compiler.compile(xcframework);
    final linked = await DartNativeLinker(context, xcframework).link(compiled);
    final appPath = await DartNativeBundleAssembler(context).assemble(linked);
    return PackResult(
      outputPath: appPath,
      sdkRoot: engine.flutterRoot,
      bundleId: request.bundleId,
      projectRoot: projectRoot,
      dartDefines: context.dartDefines,
    );
  }
}
