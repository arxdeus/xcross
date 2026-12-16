// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/dart_ios/app_framework.dart';
import 'package:xcross/src/shared/dart_ios/build_model.dart';
import 'package:xcross/src/shared/dart_ios/native_assets.dart';
import 'package:xcross/src/shared/dartnative/dartnative_bundle.dart';
import 'package:xcross/src/shared/dartnative/dartnative_pods.dart';
import 'package:xcross/src/shared/flutter/build/flutter_aot_snapshotter.dart';
import 'package:xcross/src/shared/flutter/build/ios_engine_cache.dart';
import 'package:xcross/src/shared/flutter/errors.dart';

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
        nativeAssetsRoot: _nativeAssetsRoot,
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

  // Let dn apply its platform-specific config precedence. Neither stream is
  // safe to log: the machine response may contain unrelated credentials.
  Future<String> _nativeAssetsRoot() async {
    final runtime = context.runtime;
    final runner = runtime.runner;
    final dn = runtime.host.paths.context.join(
      context.flutterRoot,
      'bin',
      runner.hostExecutableName('dn', extension: '.bat'),
    );
    final result = await runner.run(dn, const [
      'config',
      '--machine',
      '--no-version-check',
    ], workingDirectory: context.projectRoot);
    if (result.exitCode != 0) {
      throw FlutterBuildError(
        'Cannot read DartNative build settings (${result.exitCode})',
      );
    }
    return dartNativeAssetsRoot(
      runtime.host,
      result.stdout,
      context.projectRoot,
    );
  }
}

@internal
String dartNativeAssetsRoot(
  PlatformHostInterface host,
  String settings,
  String projectRoot,
) {
  final paths = host.paths.context;
  final Object? decoded;
  try {
    decoded = jsonDecode(settings);
  } on FormatException {
    throw FlutterBuildError('Invalid DartNative config response');
  }
  if (decoded is! Map<String, Object?>) {
    throw FlutterBuildError('Invalid DartNative config response');
  }
  final Object buildDir = decoded['build-dir'] ?? 'build';
  if (buildDir is! String || buildDir.isEmpty || paths.isAbsolute(buildDir)) {
    throw FlutterBuildError('DartNative build-dir must be a relative path');
  }
  // dn's nativeAssetsBuildUri resolves this as a URI, not a literal path.
  // For example, custom%20out and custom out refer to the same directory.
  try {
    final relative = Uri.parse('$buildDir/native_assets/ios/');
    if (!relative.hasScheme &&
        !relative.hasAuthority &&
        !relative.hasQuery &&
        !relative.hasFragment &&
        relative.pathSegments.every((segment) => !segment.contains('/'))) {
      final directory = paths.toUri('$projectRoot${paths.separator}');
      return paths.normalize(paths.fromUri(directory.resolveUri(relative)));
    }
  } on FormatException {
    // Never echo SDK config contents in a diagnostic.
  }
  throw FlutterBuildError('Invalid DartNative build-dir');
}
