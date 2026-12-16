// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/dartnative/dartnative_bundle.dart';
import 'package:xcross/src/shared/flutter/build/dart_plugin_registrant.dart';
import 'package:xcross/src/shared/flutter/build/flutter_aot_snapshotter.dart';
import 'package:xcross/src/shared/flutter/build/flutter_debug_bundler.dart';
import 'package:xcross/src/shared/flutter/build/ios_native_assets.dart';
import 'package:xcross/src/shared/flutter/build/ios_plugins.dart';
import 'package:xcross/src/shared/flutter/cocoapods/installed_pods.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_assets_compiler.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/flutter/flutter_kernel_compiler.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_workspace.dart';

@internal
final class FlutterArtifactCompiler<T extends PlatformHostInterface>
    implements FlutterCompileStep<T> {
  FlutterArtifactCompiler(this.context);
  final FlutterBuildContext<T> context;
  FlutterBuildRuntime<T> get runtime => context.runtime;
  String get projectRoot => context.projectRoot;
  FlutterBuildOptions get options => context.options;
  bool get swiftPmArtifactJunctionCapability =>
      context.request.swiftPmArtifactJunctionCapability;
  bool get packageLocalArtifactJunctionCapability =>
      context.request.packageLocalArtifactJunctionCapability;
  ArtifactJunctionCapabilityResolver? get artifactJunctionCapabilityResolver =>
      context.request.artifactJunctionCapabilityResolver;
  String _buildDirectory(String name) =>
      runtime.policy.buildDirectory(projectRoot, name);
  @override
  Future<FlutterCompiledArtifacts> compile() async {
    final flutterRoot = context.flutterRoot;
    final deploymentTarget = context.deploymentTarget;
    final dn = context.dartNative ? DartNativeBundle(context) : null;
    // Both Flutter assemble targets also run asset transformers. Let the
    // first transformed asset request that same build, without changing
    // when it runs for projects with no transformers.
    late final nativeBuild = runtime.runner.log.logStep(
      dn == null
          ? 'Building native assets'
          : 'Compiling DartNative code and assets',
      () => IosNativeAssetsBuilder(
        nativeAssetFrameworks: runtime.nativeAssetFrameworks,
        hooks: runtime.nativeAssetHooks,
        runner: runtime.runner,
        tools: runtime.nativeTools,
        engineCache: runtime.engineCache(flutterRoot, mode: options.buildMode),
        renderer: runtime.toolShimRenderer,
        projectRoot: projectRoot,
        flutterRoot: flutterRoot,
        deploymentTarget: deploymentTarget,
        entrypoint: options.target,
        dartDefines: context.dartDefines,
        debugSymbols: runtime.debugSymbols,
      ).build(assemble: dn?.assemble),
    );
    final appFramework = await _buildAppFramework(
      flutterRoot,
      deploymentTarget: deploymentTarget,
      dn: dn,
      assembleAssets: () async =>
          runtime.host.paths.context.dirname((await nativeBuild).manifestPath),
    );
    final nativeAssets = await nativeBuild;
    runtime.notices.copy(
      sourceFlutterAssetsDirectory: runtime.host.paths.context.dirname(
        nativeAssets.manifestPath,
      ),
      destinationFlutterAssetsDirectory: runtime.host.paths.context.join(
        appFramework,
        'flutter_assets',
      ),
    );
    await runtime.host.fileSystem
        .file(nativeAssets.manifestPath)
        .copy(
          runtime.host.fileSystem
              .file(
                runtime.host.paths.context.join(
                  appFramework,
                  'flutter_assets',
                  'NativeAssetsManifest.json',
                ),
              )
              .path,
        );
    // The app build fetches the selected engine slice. Flutter's podhelper
    // needs that slice when the Podfile runs its post_install hook.
    final plugins = await PluginDiscovery(
      runtime.host.fileSystem,
    ).discover(projectRoot, dartNative: context.dartNative);
    if (dn != null &&
        !plugins.any((plugin) => plugin.name == 'dartnative_ios')) {
      throw FlutterBuildError(
        'Missing dartnative_ios binding. Add dartnative_ios to pubspec.yaml and run `dn pub get`.',
      );
    }
    final pods = await buildFlutterPods(context, plugins);
    final pluginsBuild = await _buildPlugins(
      flutterRoot,
      plugins,
      deploymentTarget: deploymentTarget,
      pods: pods,
      verbose: runtime.runner.log.isVerbose,
    );
    return FlutterCompiledArtifacts(
      appFramework: appFramework,
      nativeAssets: nativeAssets,
      plugins: pluginsBuild,
      pods: pods,
    );
  }

  Future<String> _buildAppFramework(
    String flutterRoot, {
    required IosDeploymentTarget deploymentTarget,
    required Future<String> Function() assembleAssets,
    required DartNativeBundle<T>? dn,
  }) async {
    final assembleOut = _buildDirectory(
      options.buildMode.intermediatesDirectory,
    );
    final assembleDir = runtime.host.fileSystem.directory(assembleOut);
    if (assembleDir.existsSync()) await assembleDir.delete(recursive: true);
    await assembleDir.create(recursive: true);

    final mode = options.buildMode;
    final snapshotter = aotSnapshotter();
    final bundler = FlutterDebugBundler(
      runtime: runtime,
      assembleAssets: assembleAssets,
      assets: FlutterAssetsCompiler(
        paths: runtime.host.paths.context,
        fileSystem: runtime.host.fileSystem,
        projectRoot: projectRoot,
        flutterRoot: flutterRoot,
        flavor: options.flavor,
        // dn's generic bundle filters assets for Android. Rebuild the iOS
        // manifest normally, but retain fonts subset by its own shaker.
        dartNativeAssets: dn == null ? null : assembleAssets,
      ),
      kernel: FlutterKernelCompiler(
        runtime: runtime,
        registrant: DartPluginRegistrant(
          runtime.host.fileSystem,
          runtime.host.paths.context,
          onWarning: runtime.runner.log.logWarn,
        ),
        projectRoot: projectRoot,
        flutterRoot: flutterRoot,
        entrypoint: options.target,
        dartDefines: context.dartDefines,
        buildMode: mode,
      ),
      projectRoot: projectRoot,
      flutterRoot: flutterRoot,
      outputDir: assembleOut,
      deploymentTarget: deploymentTarget,
      entrypoint: options.target,
      treeShakeIcons: dn == null && options.shakesIcons,
      snapshotter: snapshotter,
      splitDebugInfo: options.splitDebugInfo,
      obfuscate: options.obfuscate,
    );
    final framework = await bundler.build(
      dartNativeKernel: dn == null
          ? null
          : () => assembleAssets().then(dn.kernel),
    );
    return framework;
  }

  /// Creates the AOT snapshotter from the engine the build uses, or `null`
  /// for debug builds.
  @visibleForTesting
  FlutterAotSnapshotterFactory<T>? aotSnapshotter() {
    final mode = options.buildMode.genSnapshotMode;
    if (mode == null) return null;
    final locate = runtime.aotCompilers;
    if (locate == null) {
      throw FlutterBuildError(
        '${options.buildMode.name} builds need the iOS AOT compiler, which '
        'this xcross host does not provide.',
      );
    }
    return (engineCache) async => FlutterAotSnapshotter(
      runtime: runtime,
      compiler: await locate(
        flutterRoot: engineCache.flutterRoot,
        engineDirectory: engineCache.engineDirectory,
        mode: mode,
      ),
      minimumOsVersion:
          engineCache.engineMinimumOsVersion ??
          FlutterAotSnapshotter.fallbackMinimumOsVersion,
    );
  }

  /// Build only plugins not already provided by the installed Pods graph.
  Future<SwiftPmBuildResult?> _buildPlugins(
    String flutterRoot,
    List<IosPlugin> plugins, {
    required IosDeploymentTarget deploymentTarget,
    required FlutterPodArtifacts? pods,
    required bool verbose,
  }) async {
    final nativePlugins = <IosPlugin>[];
    for (final plugin in plugins) {
      if (pods != null) {
        if (pods.products.modules.containsKey(plugin.name)) continue;
        if (!plugin.usesSwiftPackageManager && plugin.usesCocoaPods) {
          throw FlutterBuildError(
            'Plugin "${plugin.name}" was not installed by ios/Podfile. Check flutter_install_all_ios_pods in the app target.',
          );
        }
      }
      final dir = plugin.platformDirectoryName;
      if (plugin.usesSwiftPackageManager || plugin.usesCocoaPods) {
        nativePlugins.add(plugin);
      } else if (plugin.declaresNativeIosCode) {
        // The plugin's pubspec claims a native iOS pluginClass, but neither a
        // Package.swift nor a podspec turned up where they were looked for.
        // Staying silent here is what made a dropped plugin present as a black
        // screen: the app launches, then the first method channel call to the
        // missing implementation never returns.
        runtime.runner.log.logWarn(
          'Plugin "${plugin.name}" declares native iOS code but no '
          '$dir/${plugin.name}/Package.swift or $dir/${plugin.name}.podspec '
          'was found under ${plugin.packageRoot}; its plugin channels will '
          'not respond at runtime.',
        );
      }
    }
    if (nativePlugins.isEmpty) return null;

    final xcframework = runtime
        .engineCache(flutterRoot, mode: options.buildMode)
        .flutterXcframework;
    final capabilities =
        await artifactJunctionCapabilityResolver?.call() ??
        (
          swiftPmArtifact: swiftPmArtifactJunctionCapability,
          packageLocalArtifact: packageLocalArtifactJunctionCapability,
        );

    final workspace = SwiftPmWorkspace.forProject(
      projectRoot,
      policy: runtime.policy,
    );
    final builtPlugins = await runtime.plugins.build(
      configuration: options.buildMode.isPrecompiled
          ? SwiftPmBuildConfiguration.release
          : SwiftPmBuildConfiguration.debug,
      projectRoot: projectRoot,
      workspace: workspace,
      plugins: nativePlugins,
      individualRegistrants: pods?.registration.individual ?? false,
      flutterXcframework: xcframework,
      deploymentTarget: deploymentTarget,
      verbose: verbose,
      swiftPmArtifactJunctionCapability: capabilities.swiftPmArtifact,
      packageLocalArtifactJunctionCapability: capabilities.packageLocalArtifact,
    );
    return builtPlugins;
  }
}
