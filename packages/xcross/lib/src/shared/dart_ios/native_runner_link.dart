// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';
import 'package:xcross/src/shared/apple/interface_builder/main_storyboard_compiler.dart';
import 'package:xcross/src/shared/apple/xcodeproj/ios_bundle_resources.dart';
import 'package:xcross/src/shared/dart_ios/build_model.dart';
import 'package:xcross/src/shared/flutter/build/app_extension_builder.dart';
import 'package:xcross/src/shared/flutter/build/internal/runner_binary.dart';
import 'package:xcross/src/shared/flutter/build/ios_app_extensions.dart';
import 'package:xcross/src/shared/flutter/build/ios_bundle_versions.dart';
import 'package:xcross/src/shared/flutter/build/project_runner.dart';
import 'package:xcross/src/shared/flutter/build/project_runner_sources.dart';
import 'package:xcross/src/shared/flutter/build/xcode_configuration.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/extensions/app_extension_resources.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';

/// Shared native build operations for a single application and its extensions.
@internal
final class NativeRunnerLink<T extends PlatformHostInterface> {
  NativeRunnerLink(
    this.context,
    this.compiled,
    this.xcframework, {
    required this.outputPrefix,
    ProjectRunnerBuilder<T>? projectRunnerBuilder,
  }) : projectRunnerBuilder =
           projectRunnerBuilder ?? ProjectRunnerBuilder(context.runtime);
  final DartIosBuildContext<T> context;
  final DartIosCompiledArtifacts compiled;
  final String xcframework;
  final String outputPrefix;
  final ProjectRunnerBuilder<T> projectRunnerBuilder;
  RunnerStoryboard? mainStoryboard;
  String? _moduleName;

  /// The scene delegate generated for the compiled project Runner. Null when
  /// [mainStoryboard] makes the project's own one usable.
  String? generatedSceneDelegateClass;
  late final DarwinSdk sdk =
      runtime.sdkRepository.current() ??
      (throw FlutterBuildError(
        'Darwin SDK not found. '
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
    bool exportSymbols = false,
    List<String> swiftIncludePaths = const [],
  }) async {
    mainStoryboard = await _mainStoryboard();
    _moduleName = sources.moduleName;
    generatedSceneDelegateClass = mainStoryboard == null
        ? sources.generatedSceneDelegateClass
        : null;
    final binary = await projectRunnerBuilder.build(
      sources: sources,
      generateRunnerSupport: generateRunnerSupport,
      exportSymbols: exportSymbols,
      swiftIncludePaths: swiftIncludePaths,
      useMainStoryboard: mainStoryboard != null,
      sdk: sdk,
      flutterXcframework: xcframework,
      outputDir: _buildDirectory('$outputPrefix-runner-project'),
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

  Future<void> updateSymbols(String binary, {bool shim = false}) async {
    // Keep symbols beside the intermediate Runner until its app is published.
    final dsym = runtime.host.fileSystem.directory('$binary.dSYM');
    if (dsym.existsSync()) await dsym.delete(recursive: true);
    if (!shim && options.buildMode == FlutterBuildMode.release) {
      await projectRunnerBuilder.extractAndStrip(binary, dsym.path);
    }
  }

  Future<DartIosLinkedArtifacts> finish(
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

    return DartIosLinkedArtifacts(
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
          buildExtensionPods: compiled.pods?.buildExtensionPods,
          deploymentTarget: deploymentTarget,
          outputDir: _buildDirectory('$outputPrefix-extensions'),
          versions: _versions,
          flutterXcframework: flutterXcframework,
          pluginsLibrary: pluginsBuild?.libraryPath,
          pluginLinkArguments: pluginsBuild?.staticLinkArguments ?? const [],
          pluginModulesDir: pluginsBuild?.modulesDir,
        );
    return builtExtensions;
  }

  late final Future<StagedIosResources> _storyboardInputs = runtime.resources
      .storyboardInputs(
        projectRoot: projectRoot,
        configuration: context.xcodeConfiguration,
      );
  Future<InfoPlistDict?>? _infoPlist;

  /// The project's Info.plist, before its settings are expanded.
  Future<InfoPlistDict?> infoPlist() => _infoPlist ??= _storyboardInputs.then(
    (inputs) => context.loadPlistTemplate(inputs.infoPlistPath),
  );

  Future<RunnerStoryboard?> _mainStoryboard() async {
    final inputs = await _storyboardInputs;
    if (inputs.storyboards.isEmpty) return null;
    final plist = await infoPlist();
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
    return RunnerStoryboard(
      directory: parent.endsWith('.lproj')
          ? paths.join(parent, folder)
          : folder,
      compiled: compiled,
    );
  }
}
