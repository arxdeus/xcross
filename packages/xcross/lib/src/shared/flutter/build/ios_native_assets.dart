// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:cli_kit/shared/errors/errors.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/target/shared/ios_target.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/host/shared/flutter/native_host_tools.dart';
import 'package:xcross/src/shared/apple/build/apple_debug_symbols.dart';
import 'package:xcross/src/shared/flutter/build/internal/flutter_tool_workspace.dart';
import 'package:xcross/src/shared/flutter/build/internal/native_asset_frameworks.dart';
import 'package:xcross/src/shared/flutter/build/internal/native_assets_hook_discovery.dart';
import 'package:xcross/src/shared/flutter/build/internal/native_assets_manifest.dart';
import 'package:xcross/src/shared/flutter/build/ios_engine_cache.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shim_renderer.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';

/// Native code assets produced by Flutter's Dart build-hook pipeline.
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

/// Runs Flutter's iOS asset assembly to collect native assets and notices
/// without replacing xcross's custom kernel/App.framework build.
@internal
final class IosNativeAssetsBuilder<T extends PlatformHostInterface> {
  IosNativeAssetsBuilder({
    required this.engineCache,
    required this.hooks,
    required this.nativeAssetFrameworks,
    required this.renderer,
    required this.runner,
    required this.tools,
    required this.projectRoot,
    required this.flutterRoot,
    required this.deploymentTarget,
    this.entrypoint = 'lib/main.dart',
    this.dartDefines = const [],
    AppleDebugSymbols<T>? debugSymbols,
  }) : debugSymbols =
           debugSymbols ??
           AppleDebugSymbols(runner: runner, toolchain: tools.toolchain) {
    if (flutterRoot != engineCache.flutterRoot ||
        !identical(target, tools.target) ||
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

  final NativeAssetsHookDiscovery hooks;
  final NativeAssetFrameworks<T> nativeAssetFrameworks;
  final IosEngineCache<T> engineCache;
  final AppleToolShimRenderer<T> renderer;
  IosTarget<T> get target => engineCache.target;
  T get host => target.host;
  final ProcessRunner<T> runner;
  final AppleToolShimResolver<T> tools;
  final String projectRoot;
  final String flutterRoot;
  final IosDeploymentTarget deploymentTarget;
  final String entrypoint;

  /// The build's complete dart-defines (`FlutterBuildContext.dartDefines`).
  /// The kernel `flutter assemble` compiles records the uses link hooks
  /// receive, so it must see the same defines as the app's kernel.
  final List<String> dartDefines;

  /// Writes `<name>.framework.dSYM` beside each code asset framework of
  /// profile and release builds.
  final AppleDebugSymbols<T> debugSymbols;

  Future<IosNativeAssetsBuildResult> build({
    Future<void> Function(String assets, {String? iosSdk, String? path})?
    assemble,
  }) async {
    final output = engineCache.targetPolicy.buildDirectory(
      projectRoot,
      'xcross-native-assets',
    );
    final outputDirectory = host.fileSystem.directory(output);
    // Deliberately not cleared. `flutter assemble` is incremental and treats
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
      if (assemble == null) {
        final withoutHooks = await _buildBundleWithoutHooks(output);
        return withoutHooks;
      }
      await assemble(assets);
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
    final workspace = assemble != null
        ? null
        : await FlutterToolWorkspace.create(
            flutterRoot: flutterRoot,
            engineCache: engineCache,
          );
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
      if (assemble == null) {
        await _runFlutterAssemble(
          output,
          shims.path,
          config.iosSdk,
          workspace!,
        );
      } else {
        await assemble(
          assets,
          iosSdk: config.iosSdk,
          path: _prependPath(
            shims.path,
            runner.environmentValue(runner.effectiveEnvironment, 'PATH'),
          ),
        );
      }
    } finally {
      try {
        await shims.delete(recursive: true);
      } finally {
        await workspace?.dispose();
      }
    }

    if (!host.fileSystem.file(manifest).existsSync()) {
      throw FlutterBuildError(
        'Flutter native-assets build did not produce $manifest',
      );
    }

    final manifestFile = host.fileSystem.file(manifest);
    final original = await manifestFile.readAsString();
    final normalized = normalizeIosNativeAssetsManifest(original);
    if (normalized != original) await manifestFile.writeAsString(normalized);

    final sources = nativeAssetFrameworks.collect(
      normalized,
      output,
      projectRoot: projectRoot,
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

  Future<IosNativeAssetsBuildResult> _buildBundleWithoutHooks(
    String output,
  ) async {
    await engineCache.ensureArtifactsAvailable();
    final workspace = await FlutterToolWorkspace.create(
      flutterRoot: flutterRoot,
      engineCache: engineCache,
    );
    final assets = host.paths.context.join(
      output,
      'App.framework',
      'flutter_assets',
    );
    try {
      await runner.runChecked(
        workspace.dart,
        [workspace.flutterToolsSnapshot, ...assembleArguments(output: assets)],
        workingDirectory: projectRoot,
        environment: {'FLUTTER_ROOT': workspace.flutterRoot},
        inheritStdio: runner.log.isVerbose,
        label: 'Flutter asset bundle',
      );
    } finally {
      await workspace.dispose();
    }

    final manifest = host.paths.context.join(
      assets,
      'NativeAssetsManifest.json',
    );
    if (!host.fileSystem.file(manifest).existsSync()) {
      throw FlutterBuildError('Flutter asset bundle did not produce $manifest');
    }
    return IosNativeAssetsBuildResult(
      manifestPath: manifest,
      frameworks: const [],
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

  /// Flutter assemble inputs shared by the bundle and native-hook targets.
  /// Using assemble also preserves explicit FLUTTER_APP_FLAVOR overrides,
  /// which the higher-level `build bundle` command rejects.
  @visibleForTesting
  List<String> assembleArguments({required String output, String? iosSdk}) => [
    'assemble',
    '--no-version-check',
    '-o',
    output,
    '-dTargetPlatform=ios',
    '-dBuildMode=${engineCache.mode.name}',
    '-dIosArchs=arm64',
    if (iosSdk != null) '-dSdkRoot=$iosSdk',
    '-dTargetFile=$entrypoint',
    '-dIosDeploymentTarget=${deploymentTarget.version}',
    '--DartDefines=${dartDefines.map((define) => base64.encode(utf8.encode(define))).join(',')}',
    if (iosSdk != null)
      'debug_ios_bundle_flutter_assets'
    else
      'copy_flutter_bundle',
  ];

  Future<void> _runFlutterAssemble(
    String output,
    String shimDirectory,
    String iosSdk,
    FlutterToolWorkspace workspace,
  ) async {
    final diagnostic = switch (engineCache.hostTools) {
      final NativeAssetLaunchDiagnostics policy =>
        policy.nativeAssetLaunchDiagnostic(workspace.flutterRoot),
      _ => null,
    };
    try {
      await runner.runChecked(
        workspace.dart,
        [
          workspace.flutterToolsSnapshot,
          ...assembleArguments(output: output, iosSdk: iosSdk),
        ],
        workingDirectory: projectRoot,
        // Flutter's hook runner sanitizes its environment. Tool shims therefore
        // embed resolved paths rather than reading xcross-specific variables.
        environment: {
          'FLUTTER_ROOT': workspace.flutterRoot,
          'PATH': _prependPath(
            shimDirectory,
            runner.environmentValue(runner.effectiveEnvironment, 'PATH'),
          ),
        },
        inheritStdio: runner.log.isVerbose && diagnostic == null,
        captureAndEcho: runner.log.isVerbose && diagnostic != null,
        label: 'Flutter native assets',
      );
    } on CliError catch (error) {
      if (diagnostic != null &&
          error.message.toLowerCase().contains(
            diagnostic.outputFragment.toLowerCase(),
          )) {
        throw FlutterBuildError('${diagnostic.hint}\n\n${error.message}');
      }
      rethrow;
    }
  }

  String _prependPath(String directory, String? base) =>
      host.environment.joinPathList([
        directory,
        if (base != null && base.isNotEmpty)
          ...host.environment.splitPathList(base),
      ]);
}
