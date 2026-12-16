// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/dart_ios/build_model.dart';
import 'package:xcross/src/shared/dartnative/dartnative_bundle_assembler.dart';
import 'package:xcross/src/shared/dartnative/dartnative_compiler.dart';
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
  static Future<PackResult> pack<T extends PlatformHostInterface>({
    required FlutterBuildRuntime<T> runtime,
    required FlutterBuildOptions options,
    required String projectRoot,
  }) async {
    options.validate(
      supportsPrecompiledModes: runtime.policy.supportsPrecompiledModes,
    );
    final bundleId = runtime.bundleIds.resolve(
      projectRoot,
      baseConfiguration: xcodeBaseConfiguration(options.buildMode),
      flavor: options.flavor,
    );
    final request = DartIosBuildRequest(
      runtime: runtime,
      projectRoot: projectRoot,
      bundleId: bundleId,
      options: options,
    );
    runtime.runner.log.logInfo('Version', request.versions.describe());
    final context = await DartNativeProjectResolver<T>().resolve(request);
    // Never mix the SDK's precompiled Dart libraries with stock artifacts.
    final engine = runtime.engineCache(
      context.flutterRoot,
      mode: options.buildMode,
      sdkOnly: true,
      precacheHint: 'Run `dn precache --ios --force` with this SDK.',
    );
    final compiled = await DartNativeCompiler(context, engine).compile();
    final linked = await DartNativeLinker(
      context,
      engine.flutterXcframework,
    ).link(compiled);
    final appPath = await DartNativeBundleAssembler(context).assemble(linked);
    return PackResult(
      outputPath: appPath,
      bundleId: bundleId,
      projectRoot: projectRoot,
      dartDefines: context.dartDefines,
    );
  }
}
