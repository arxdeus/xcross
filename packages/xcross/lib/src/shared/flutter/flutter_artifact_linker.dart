// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/dart_ios/native_runner_link.dart';
import 'package:xcross/src/shared/flutter/build/project_runner.dart';
import 'package:xcross/src/shared/flutter/build/project_runner_sources.dart';
import 'package:xcross/src/shared/flutter/build/runner_shim.dart';
import 'package:xcross/src/shared/flutter/build/ui_scene_migration.dart';
import 'package:xcross/src/shared/flutter/build/xcode_configuration.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';

/// Fallback runner-shim builder seam for [FlutterArtifactLinker] tests.
@internal
typedef RunnerShimBuild =
    Future<String> Function({
      required String projectRoot,
      required DarwinSdk sdk,
      required String flutterXcframework,
      required String outputDir,
      required IosDeploymentTarget deploymentTarget,
      String? pluginsLibrary,
      List<String> pluginLinkArguments,
      List<String> nativeAssetFrameworks,
      bool verbose,
    });

@internal
final class FlutterArtifactLinker<T extends PlatformHostInterface>
    implements FlutterLinkStep<T> {
  FlutterArtifactLinker(
    this.context, {
    ProjectRunnerBuilder<T>? projectRunnerBuilder,
    RunnerShimBuild? buildRunnerShim,
  }) : _projectRunnerBuilder = projectRunnerBuilder,
       _buildRunnerShim = buildRunnerShim;
  final FlutterBuildContext<T> context;
  final ProjectRunnerBuilder<T>? _projectRunnerBuilder;
  final RunnerShimBuild? _buildRunnerShim;
  @override
  Future<FlutterLinkedArtifacts> link(FlutterCompiledArtifacts compiled) async {
    final runtime = context.runtime;
    final options = context.options;
    final native = NativeRunnerLink(
      context,
      compiled,
      runtime
          .engineCache(context.flutterRoot, mode: options.buildMode)
          .flutterXcframework,
      outputPrefix: 'xcross-flutter',
      projectRunnerBuilder: _projectRunnerBuilder,
    );
    UiSceneMigration? migration;
    final projectRunner = await ProjectRunner.forRuntime(
      runtime,
      projectRoot: context.projectRoot,
      baseConfiguration: xcodeBaseConfiguration(options.buildMode),
      flavor: options.flavor,
      warnings: context.warnings,
      compile: native.compile,
      migrate: (sources) async =>
          migration = await _migrateToScenes(sources, native),
    ).build(usesMainStoryboard: () => native.mainStoryboard != null);
    final binary =
        projectRunner ??
        await (_buildRunnerShim ??
            RunnerShim(runtime, pods: compiled.pods).buildRunnerBinary)(
          projectRoot: context.projectRoot,
          sdk: native.sdk,
          flutterXcframework: native.xcframework,
          outputDir: runtime.policy.buildDirectory(
            context.projectRoot,
            'xcross-flutter-runner-bin',
          ),
          deploymentTarget: context.deploymentTarget,
          pluginsLibrary: compiled.plugins?.libraryPath,
          pluginLinkArguments: native.pluginLinkArguments,
          nativeAssetFrameworks: await native.requiredNativeFrameworks(),
          verbose: runtime.runner.log.isVerbose,
        );
    await native.updateSymbols(binary, shim: projectRunner == null);
    final linked = await native.finish(
      binary,
      sceneDelegateClass: projectRunner == null
          ? null
          : native.mainStoryboard == null
          ? ProjectRunnerBuilder.sceneDelegateClass
          : migration?.isMigrated ?? false
          ? UiSceneMigration.delegateClass
          : null,
    );
    return linked;
  }

  Future<UiSceneMigration?> _migrateToScenes(
    ProjectRunnerSources sources,
    NativeRunnerLink<T> native,
  ) async {
    final runtime = context.runtime;
    final enabled = UiSceneMigration.isEnabled(
      environment: runtime.runner.environmentValue(
        runtime.runner.effectiveEnvironment,
        UiSceneMigration.environmentKey,
      ),
      manifest: context.request.pubspec.uiSceneMigration,
    );
    if (!enabled ||
        !UiSceneMigration.isSupported(
          native.xcframework,
          files: runtime.host.fileSystem,
          paths: runtime.host.paths.context,
        )) {
      return null;
    }
    final migration = await UiSceneMigration.apply(
      sources,
      infoPlist: await native.infoPlist(),
      outputDir: runtime.policy.buildDirectory(
        context.projectRoot,
        'xcross-flutter-uiscene',
      ),
      files: runtime.host.fileSystem,
      paths: runtime.host.paths.context,
    );
    return migration;
  }
}
