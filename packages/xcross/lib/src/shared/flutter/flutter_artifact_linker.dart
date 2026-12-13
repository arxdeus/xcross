// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/flutter/build/app_extension_builder.dart';
import 'package:xcross/src/shared/flutter/build/internal/runner_binary.dart';
import 'package:xcross/src/shared/flutter/build/ios_app_extensions.dart';
import 'package:xcross/src/shared/flutter/build/ios_bundle_versions.dart';
import 'package:xcross/src/shared/flutter/build/project_runner.dart';
import 'package:xcross/src/shared/flutter/build/runner_shim.dart';
import 'package:xcross/src/shared/flutter/build/xcode_configuration.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/extensions/app_extension_resources.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';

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
  FlutterBuildRuntime<T> get runtime => context.runtime;
  String get projectRoot => context.projectRoot;
  String get bundleId => context.bundleId;
  FlutterBuildOptions get options => context.options;
  IosBundleVersions get _versions => context.versions;
  String _buildDirectory(String name) =>
      runtime.policy.buildDirectory(projectRoot, name);
  @override
  Future<FlutterLinkedArtifacts> link(FlutterCompiledArtifacts compiled) async {
    final flutterRoot = context.flutterRoot;
    final deploymentTarget = context.deploymentTarget;
    final requiredNativeFrameworks = await runtime.nativeAssetFrameworks
        .requiredByPlugins(
          compiled.nativeAssets.frameworks,
          compiled.plugins?.dylibPaths ?? const [],
        );
    final runnerResult = await _buildRunnerBinary(
      flutterRoot,
      deploymentTarget: deploymentTarget,
      pluginsLibrary: compiled.plugins?.libraryPath,
      pluginModulesDir: compiled.plugins?.modulesDir,
      pluginFrameworkPaths: compiled.plugins?.frameworkPaths ?? const [],
      pluginModuleMapFiles: compiled.plugins?.moduleMapFiles ?? const [],
      nativeAssetFrameworks: requiredNativeFrameworks,
      verbose: runtime.runner.log.isVerbose,
    );

    final extensions = await _buildAppExtensions(
      deploymentTarget: deploymentTarget,
      flutterXcframework: runnerResult.xcframework,
      pluginsBuild: compiled.plugins,
    );

    return FlutterLinkedArtifacts(
      compiled: compiled,
      runner: runnerResult,
      extensions: extensions,
    );
  }

  Future<List<BuiltAppExtension>> _buildAppExtensions({
    required IosDeploymentTarget deploymentTarget,
    required String flutterXcframework,
    SwiftPmBuildResult? pluginsBuild,
  }) async {
    final discovered = runtime.extensions.discover(
      projectRoot,
      baseConfiguration: xcodeBaseConfiguration(options.buildMode),
      flavor: options.flavor,
    );
    if (discovered.isEmpty) return const [];

    final buildable = <IosAppExtension>[];
    for (final extension in discovered) {
      if (extension.suffixUnder(bundleId) == null) {
        runtime.runner.log.logWarn(
          'Skipping app extension "${extension.name}": its bundle id '
          '${extension.bundleId} is not nested under the app id $bundleId.',
        );
        continue;
      }
      buildable.add(extension);
    }

    final builtExtensions =
        await AppExtensionBuilder(
          runtime,
          AppExtensionResources(
            fileSystem: runtime.host.fileSystem,
            log: runtime.runner.log,
          ),
        ).buildAll(
          projectRoot: projectRoot,
          extensions: buildable,
          deploymentTarget: deploymentTarget,
          outputDir: _buildDirectory('xcross-flutter-extensions'),
          versions: _versions,
          flutterXcframework: flutterXcframework,
          pluginsLibrary: pluginsBuild?.libraryPath,
          pluginModulesDir: pluginsBuild?.modulesDir,
        );
    return builtExtensions;
  }

  /// Compile the Runner executable (project Runner when `XCROSS_RUNNER=project`
  /// succeeds, otherwise the ObjC Runner shim) and return both the xcframework
  /// path and the linked Runner binary path.
  Future<RunnerBinary> _buildRunnerBinary(
    String flutterRoot, {
    required IosDeploymentTarget deploymentTarget,
    required bool verbose,
    String? pluginsLibrary,
    String? pluginModulesDir,
    List<String> pluginFrameworkPaths = const [],
    List<String> pluginModuleMapFiles = const [],
    List<String> nativeAssetFrameworks = const [],
  }) async {
    final xcframework = runtime
        .engineCache(flutterRoot, mode: options.buildMode)
        .flutterXcframework;

    final darwin = runtime.sdkRepository.current();
    if (darwin == null) {
      throw FlutterBuildError(
        'FlutterPacker: Darwin SDK not found. '
        'Install with `xcross sdk install <Xcode.xip|Xcode.app>`.',
      );
    }

    final projectRunnerBuilder =
        _projectRunnerBuilder ?? ProjectRunnerBuilder(runtime);
    final projectRunner = await ProjectRunner.forRuntime(
      runtime,
      projectRoot: projectRoot,
      baseConfiguration: xcodeBaseConfiguration(options.buildMode),
      flavor: options.flavor,
      warnings: context.warnings,
      compile: (sources) => projectRunnerBuilder.build(
        sources: sources,
        sdk: darwin,
        flutterXcframework: xcframework,
        outputDir: _buildDirectory('xcross-flutter-runner-project'),
        deploymentTarget: deploymentTarget,
        buildMode: options.buildMode,
        pluginsLibrary: pluginsLibrary,
        pluginModulesDir: pluginModulesDir,
        pluginFrameworkPaths: pluginFrameworkPaths,
        pluginModuleMapFiles: pluginModuleMapFiles,
        nativeAssetFrameworks: nativeAssetFrameworks,
      ),
    ).build();
    final runnerBinary =
        projectRunner ??
        await (_buildRunnerShim ?? RunnerShim(runtime).buildRunnerBinary)(
          projectRoot: projectRoot,
          sdk: darwin,
          flutterXcframework: xcframework,
          outputDir: _buildDirectory('xcross-flutter-runner-bin'),
          deploymentTarget: deploymentTarget,
          pluginsLibrary: pluginsLibrary,
          nativeAssetFrameworks: nativeAssetFrameworks,
          verbose: verbose,
        );

    final iosSdk = runtime.sdkRepository.iosSdk(
      darwin,
      target: deploymentTarget.platform,
    );
    return RunnerBinary(
      xcframework: xcframework,
      runnerBinary: runnerBinary,
      sdkName: p.basenameWithoutExtension(iosSdk).toLowerCase(),
      sdkPath: iosSdk,
      sceneDelegateClass: projectRunner == null
          ? null
          : ProjectRunnerBuilder.sceneDelegateClass,
    );
  }
}
