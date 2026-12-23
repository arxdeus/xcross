// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/dart_ios/app_framework.dart';
import 'package:xcross/src/shared/flutter/build/dart_plugin_registrant.dart';
import 'package:xcross/src/shared/flutter/build/flutter_aot_snapshotter.dart';
import 'package:xcross/src/shared/flutter/build/icon_tree_shaker.dart';
import 'package:xcross/src/shared/flutter/build/ios_native_assets.dart';
import 'package:xcross/src/shared/flutter/build/ios_plugins.dart';
import 'package:xcross/src/shared/flutter/cocoapods/installed_pods.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/flutter/flutter_kernel_compiler.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_kernel.dart';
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

  @override
  Future<FlutterCompiledArtifacts> compile() async {
    final flutterRoot = context.flutterRoot;
    final deploymentTarget = context.deploymentTarget;
    final mode = options.buildMode;
    final engine = runtime.engineCache(flutterRoot, mode: mode);
    final framework = DartAppFramework(
      context,
      engine,
      mode.intermediatesDirectory,
    );
    final scratch = runtime.host.fileSystem.directory(framework.outputDir);
    if (scratch.existsSync()) await scratch.delete(recursive: true);
    await runtime.runner.log.logStep(
      'Fetching Flutter engine artifacts',
      engine.ensureArtifactsAvailable,
    );
    final aot = await FlutterAotSnapshotter.forEngine(runtime, engine);
    final kernel = FlutterKernelCompiler(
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
    );
    final FlutterKernel(:appDill, :dartPluginRegistrantUri) = await kernel
        .compile(engine);
    if (options.shakesIcons) await engine.ensureFontSubsetAvailable();
    // Defer Flutter assemble until a transformer or the manifest needs it.
    late final nativeBuild = runtime.runner.log.logStep(
      'Building native assets',
      () => IosNativeAssetsBuilder.forBuild(context, engine).build(),
    );
    await framework.build(
      appDill: appDill,
      aot: aot,
      nativeAssets: () => nativeBuild,
      icons: options.shakesIcons
          ? IconTreeShaker(
              runner: runtime.runner,
              dart: engine.dart,
              constFinder: engine.constFinder,
              fontSubset: engine.fontSubset,
              recordedUsesPath: kernel.recordedUsesPath(engine, appDill),
            )
          : null,
    );
    // The app build fetches the selected engine slice. Flutter's podhelper
    // needs that slice when the Podfile runs its post_install hook.
    final plugins = await PluginDiscovery(
      runtime.host.fileSystem,
    ).discover(projectRoot);
    final pods = await buildFlutterPods(context, plugins);
    final pluginsBuild = await _buildPlugins(
      engine.flutterXcframework,
      plugins,
      deploymentTarget: deploymentTarget,
      pods: pods,
      verbose: runtime.runner.log.isVerbose,
    );
    return FlutterCompiledArtifacts(
      appFramework: framework.appFramework,
      nativeAssets: await nativeBuild,
      plugins: pluginsBuild,
      pods: pods,
      dartPluginRegistrantUri: dartPluginRegistrantUri,
    );
  }

  /// Build only plugins not already provided by the installed Pods graph.
  Future<SwiftPmBuildResult?> _buildPlugins(
    String xcframework,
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
