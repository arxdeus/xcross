// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/interface_builder/main_storyboard_compiler.dart';
import 'package:xcross/src/shared/flutter/build/app_extension_builder.dart';
import 'package:xcross/src/shared/flutter/build/internal/runner_binary.dart';
import 'package:xcross/src/shared/flutter/build/ios_app_extensions.dart';
import 'package:xcross/src/shared/flutter/build/ios_bundle_versions.dart';
import 'package:xcross/src/shared/flutter/build/project_runner.dart';
import 'package:xcross/src/shared/flutter/build/project_runner_sources.dart';
import 'package:xcross/src/shared/flutter/build/runner_shim.dart';
import 'package:xcross/src/shared/flutter/build/xcode_configuration.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/extensions/app_extension_resources.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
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
      projectRunnerBuilder: _projectRunnerBuilder,
    );
    final projectRunner = await ProjectRunner.forRuntime(
      runtime,
      projectRoot: context.projectRoot,
      baseConfiguration: xcodeBaseConfiguration(options.buildMode),
      flavor: options.flavor,
      warnings: context.warnings,
      compile: native.compile,
    ).build(usesMainStoryboard: () => native.mainStoryboard != null);
    await native.updateSymbols(projectRunner);
    final binary =
        projectRunner ??
        await (_buildRunnerShim ??
            RunnerShim(runtime, pods: compiled.pods).buildRunnerBinary)(
          projectRoot: context.projectRoot,
          sdk: native.sdk,
          flutterXcframework: native.xcframework,
          outputDir: native._buildDirectory('xcross-flutter-runner-bin'),
          deploymentTarget: context.deploymentTarget,
          pluginsLibrary: compiled.plugins?.libraryPath,
          pluginLinkArguments: native.pluginLinkArguments,
          nativeAssetFrameworks: await native.requiredNativeFrameworks(),
          verbose: runtime.runner.log.isVerbose,
        );
    final linked = await native.finish(
      binary,
      sceneDelegateClass: projectRunner == null || native.mainStoryboard != null
          ? null
          : ProjectRunnerBuilder.sceneDelegateClass,
    );
    return linked;
  }
}

/// Shared native build operations for a single application and its extensions.
@internal
final class NativeRunnerLink<T extends PlatformHostInterface> {
  NativeRunnerLink(
    this.context,
    this.compiled,
    this.xcframework, {
    ProjectRunnerBuilder<T>? projectRunnerBuilder,
  }) : projectRunnerBuilder =
           projectRunnerBuilder ?? ProjectRunnerBuilder(context.runtime);
  final FlutterBuildContext<T> context;
  final FlutterCompiledArtifacts compiled;
  final String xcframework;
  final ProjectRunnerBuilder<T> projectRunnerBuilder;
  RunnerStoryboard? mainStoryboard;
  String? _moduleName;
  late final DarwinSdk sdk =
      runtime.sdkRepository.current() ??
      (throw FlutterBuildError(
        'FlutterPacker: Darwin SDK not found. '
        'Install with `xcross sdk install <Xcode.xip|Xcode.app>`.',
      ));
  FlutterBuildRuntime<T> get runtime => context.runtime;
  String get projectRoot => context.projectRoot;
  String get bundleId => context.bundleId;
  FlutterBuildOptions get options => context.options;
  IosBundleVersions get _versions => context.versions;
  String _buildDirectory(String name) =>
      runtime.policy.buildDirectory(projectRoot, name);
  List<String> get pluginLinkArguments => [
    ...?compiled.plugins?.staticLinkArguments,
    ...?compiled.pods?.products.linkFlags,
  ];
  Future<List<String>> requiredNativeFrameworks() =>
      runtime.nativeAssetFrameworks.requiredByPlugins(
        compiled.nativeAssets.frameworks,
        compiled.plugins?.dylibPaths ?? const [],
      );

  Future<String> compile(
    ProjectRunnerSources sources, {
    bool generateRunnerSupport = true,
    bool linkPodRegistrant = true,
    bool exportSymbols = false,
    List<String> swiftIncludePaths = const [],
  }) async {
    mainStoryboard = await _mainStoryboard();
    _moduleName = sources.moduleName;
    final binary = await projectRunnerBuilder.build(
      sources: sources,
      generateRunnerSupport: generateRunnerSupport,
      linkPodRegistrant: linkPodRegistrant,
      exportSymbols: exportSymbols,
      swiftIncludePaths: swiftIncludePaths,
      useMainStoryboard: mainStoryboard != null,
      sdk: sdk,
      flutterXcframework: xcframework,
      outputDir: _buildDirectory('xcross-flutter-runner-project'),
      deploymentTarget: context.deploymentTarget,
      buildMode: options.buildMode,
      pods: compiled.pods,
      pluginsLibrary: compiled.plugins?.libraryPath,
      pluginLinkArguments: pluginLinkArguments,
      pluginProducts: compiled.plugins?.dynamicProducts ?? const [],
      pluginModulesDir: compiled.plugins?.modulesDir,
      pluginFrameworkPaths: compiled.plugins?.frameworkPaths ?? const [],
      pluginModuleMapFiles: [
        ...?compiled.plugins?.moduleMapFiles,
        ...?compiled.pods?.products.moduleMaps,
      ],
      nativeAssetFrameworks: await requiredNativeFrameworks(),
    );
    return binary;
  }

  Future<void> updateSymbols(String? projectRunner) async {
    final dsym = runtime.host.fileSystem.directory(
      runtime.host.paths.context.join(
        runtime.policy.outputDirectory(projectRoot),
        '${context.appName}.app.dSYM',
      ),
    );
    if (dsym.existsSync()) await dsym.delete(recursive: true);
    if (projectRunner != null &&
        options.buildMode == FlutterBuildMode.release) {
      await projectRunnerBuilder.extractAndStrip(projectRunner, dsym.path);
    }
  }

  Future<FlutterLinkedArtifacts> finish(
    String runnerBinary, {
    String? sceneDelegateClass,
  }) async {
    final deploymentTarget = context.deploymentTarget;
    final iosSdk = runtime.sdkRepository.iosSdk(
      sdk,
      target: deploymentTarget.platform,
    );
    final runnerResult = RunnerBinary(
      xcframework: xcframework,
      runnerBinary: runnerBinary,
      sdkName: p.basenameWithoutExtension(iosSdk).toLowerCase(),
      sdkPath: iosSdk,
      mainStoryboard: mainStoryboard,
      moduleName: _moduleName,
      sceneDelegateClass: sceneDelegateClass,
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
          pluginLinkArguments: pluginsBuild?.staticLinkArguments ?? const [],
          pluginModulesDir: pluginsBuild?.modulesDir,
        );
    return builtExtensions;
  }

  Future<RunnerStoryboard?> _mainStoryboard() async {
    final inputs = await runtime.resources.storyboardInputs(
      projectRoot: projectRoot,
      configuration: context.xcodeConfiguration,
    );
    if (inputs.storyboards.isEmpty) return null;
    final plist = await context.loadPlistTemplate(inputs.infoPlistPath);
    if (plist == null) return null;
    final names = <String>{};
    if (plist['UIMainStoryboardFile'] case final String name) names.add(name);
    if (plist['UIApplicationSceneManifest'] case {
      'UISceneConfigurations': {
        'UIWindowSceneSessionRoleApplication': final List<Object?> scenes,
      },
    }) {
      for (final scene in scenes) {
        if (scene case {'UISceneStoryboardFile': final String name}) {
          names.add(name);
        }
      }
    }
    if (names.length != 1) return null;
    final paths = runtime.host.paths.context;
    final source = inputs.storyboard(names.single, paths);
    if (source == null) return null;
    final compiled = MainStoryboardCompiler.compile(
      await runtime.host.fileSystem.file(source).readAsString(),
    );
    if (compiled == null) return null;
    final parent = paths.basename(paths.dirname(source));
    final folder = paths.basename(paths.setExtension(source, '.storyboardc'));
    return (
      directory: parent.endsWith('.lproj')
          ? paths.join(parent, folder)
          : folder,
      compiled: compiled,
    );
  }
}
