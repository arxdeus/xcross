// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/target/shared/ios_target.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/build/apple_debug_symbols.dart';
import 'package:xcross/src/shared/dart_ios/build_model.dart';
import 'package:xcross/src/shared/flutter/build/internal/native_asset_frameworks.dart';
import 'package:xcross/src/shared/flutter/build/internal/native_assets_hook_discovery.dart';
import 'package:xcross/src/shared/flutter/build/internal/native_assets_manifest.dart';
import 'package:xcross/src/shared/flutter/build/ios_engine_cache.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shim_renderer.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';

@internal
List<String> iosSdkAssembleFlags({
  required String output,
  required String buildMode,
  required String entrypoint,
  required IosDeploymentTarget deploymentTarget,
  required List<String> dartDefines,
  String? iosSdk,
}) => [
  'assemble',
  '--no-version-check',
  '-o',
  output,
  '-dTargetPlatform=ios',
  '-dBuildMode=$buildMode',
  '-dIosArchs=arm64',
  if (iosSdk != null) '-dSdkRoot=$iosSdk',
  '-dTargetFile=$entrypoint',
  '-dIosDeploymentTarget=${deploymentTarget.version}',
  '--DartDefines=${dartDefines.map((define) => base64.encode(utf8.encode(define))).join(',')}',
];

/// Native code assets produced by Dart build hooks.
@internal
@immutable
final class IosNativeAssetsBuildResult {
  const IosNativeAssetsBuildResult({
    required this.manifestPath,
    required this.frameworks,
  });

  final String manifestPath;
  final List<String> frameworks;
}

/// Prepare the Apple tool shims and stage native hook outputs. SDK-specific
/// commands and workspaces are owned by the caller.
@internal
base class DartIosNativeAssets<T extends PlatformHostInterface> {
  DartIosNativeAssets({
    required this.engineCache,
    required this.hooks,
    required this.nativeAssetFrameworks,
    required this.renderer,
    required this.runner,
    required this.tools,
    required this.projectRoot,
    required this.deploymentTarget,
    AppleDebugSymbols<T>? debugSymbols,
  }) : debugSymbols =
           debugSymbols ??
           AppleDebugSymbols(runner: runner, toolchain: tools.toolchain) {
    if (!identical(target, tools.target) ||
        !identical(host, runner.host) ||
        !identical(host, renderer.host) ||
        !identical(host, tools.host) ||
        !identical(host, this.debugSymbols.host) ||
        !identical(runner, nativeAssetFrameworks.runner) ||
        !identical(host.fileSystem, nativeAssetFrameworks.fileSystem) ||
        !identical(host.paths.context, nativeAssetFrameworks.paths)) {
      throw ArgumentError(
        'Native assets collaborators must share one target and host',
      );
    }
  }

  DartIosNativeAssets.forBuild(
    DartIosBuildContext<T> context,
    IosEngineCache<T> engine,
  ) : this(
        engineCache: engine,
        projectRoot: context.projectRoot,
        deploymentTarget: context.deploymentTarget,
        nativeAssetFrameworks: context.runtime.nativeAssetFrameworks,
        hooks: context.runtime.nativeAssetHooks,
        runner: context.runtime.runner,
        tools: context.runtime.nativeTools,
        renderer: context.runtime.toolShimRenderer,
        debugSymbols: context.runtime.debugSymbols,
      );

  final NativeAssetsHookDiscovery hooks;
  final NativeAssetFrameworks<T> nativeAssetFrameworks;
  final IosEngineCache<T> engineCache;
  final AppleToolShimRenderer<T> renderer;
  IosTarget<T> get target => engineCache.target;
  T get host => target.host;
  final ProcessRunner<T> runner;
  final AppleToolShimResolver<T> tools;
  final String projectRoot;
  final IosDeploymentTarget deploymentTarget;

  /// Writes `<name>.framework.dSYM` beside each code asset framework of
  /// profile and release builds.
  final AppleDebugSymbols<T> debugSymbols;

  Future<IosNativeAssetsBuildResult> stage({
    required String outputName,
    required Future<void> Function(
      String output,
      String assets, {
      String? iosSdk,
      String? path,
    })
    assemble,
    Future<String> Function()? nativeAssetsRoot,
  }) async {
    final output = engineCache.targetPolicy.buildDirectory(
      projectRoot,
      outputName,
    );
    final outputDirectory = host.fileSystem.directory(output);
    // Deliberately not cleared. SDK assembly is incremental and treats
    // this directory as its output set, so deleting it forced every target,
    // including every native build hook, to re-run on each build.
    await outputDirectory.create(recursive: true);
    final assets = host.paths.context.join(
      output,
      'App.framework',
      'flutter_assets',
    );
    final manifest = host.paths.context.join(
      assets,
      'NativeAssetsManifest.json',
    );

    if (!await hooks.hasBuildHooks(projectRoot)) {
      await assemble(output, assets);
      if (!host.fileSystem.file(manifest).existsSync()) {
        throw FlutterBuildError('Asset bundle did not produce $manifest');
      }
      return IosNativeAssetsBuildResult(
        manifestPath: manifest,
        frameworks: const [],
      );
    }

    final config = await tools.resolve(deploymentTarget.version);
    final forwarder = await tools.resolveNativeAssetToolForwarder(
      tools.executable,
    );
    await engineCache.ensureArtifactsAvailable();
    final shims = await host.fileSystem
        .directory(host.paths.temporaryRoot)
        .createTemp('xcross-apple-tools-');
    try {
      await installAppleToolShims(
        shims.path,
        config,
        renderer: renderer,
        toolForwarderExecutable: forwarder,
      );
      await assemble(
        output,
        assets,
        iosSdk: config.iosSdk,
        path: _prependPath(
          shims.path,
          runner.environmentValue(runner.effectiveEnvironment, 'PATH'),
        ),
      );
    } finally {
      await shims.delete(recursive: true);
    }

    if (!host.fileSystem.file(manifest).existsSync()) {
      throw FlutterBuildError('Native-assets build did not produce $manifest');
    }

    final manifestFile = host.fileSystem.file(manifest);
    final original = await manifestFile.readAsString();
    final normalized = normalizeIosNativeAssetsManifest(original);
    if (normalized != original) await manifestFile.writeAsString(normalized);

    final sources = nativeAssetFrameworks.collect(
      normalized,
      output,
      projectRoot: projectRoot,
      nativeAssetsRoot: await nativeAssetsRoot?.call(),
    );
    final frameworks = await nativeAssetFrameworks.stage(sources, output);
    await nativeAssetFrameworks.thin(frameworks, lipo: config.lipo);
    if (engineCache.mode.isPrecompiled) {
      final pending = <String>[];
      for (var i = 0; i < frameworks.length; i++) {
        if (!await nativeAssetFrameworks.stageMatchingDsym(
          sources[i],
          frameworks[i],
          output,
        )) {
          pending.add(frameworks[i]);
        }
      }
      if (pending.isNotEmpty) await stripFrameworks(pending);
    }
    await nativeAssetFrameworks.align(frameworks);
    await nativeAssetFrameworks.normalize(frameworks);

    return IosNativeAssetsBuildResult(
      manifestPath: manifest,
      frameworks: frameworks,
    );
  }

  /// Writes the dSYM of each code asset of profile and release builds next
  /// to its framework, then strips local and debug symbols, as flutter_tools
  /// does (`dsymutil`, then `strip -x -S`). Debug builds keep them.
  @visibleForTesting
  Future<void> stripFrameworks(Iterable<String> frameworks) async {
    if (!engineCache.mode.isPrecompiled) return;
    final binaries = {
      for (final framework in frameworks)
        framework: host.paths.context.join(
          framework,
          host.paths.context.basenameWithoutExtension(framework),
        ),
    };
    for (final MapEntry(key: framework, value: binary) in binaries.entries) {
      await debugSymbols.extract(binary, '$framework.dSYM');
    }
    final strip = await tools.toolchain.locateLlvmTool('llvm-strip');
    if (strip == null) {
      runner.log.logWarn(
        'llvm-strip not found; native asset frameworks keep their symbols.',
      );
      return;
    }
    for (final binary in binaries.values) {
      await runner.runChecked(strip, [
        '-x',
        '-S',
        binary,
        '-o',
        binary,
      ], label: 'llvm-strip');
    }
  }

  String _prependPath(String directory, String? base) =>
      host.environment.joinPathList([
        directory,
        if (base != null && base.isNotEmpty)
          ...host.environment.splitPathList(base),
      ]);
}
