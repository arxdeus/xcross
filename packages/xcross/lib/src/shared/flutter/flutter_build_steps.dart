// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_pipeline.dart';
import 'package:xcross/src/shared/cocoapods/pod_products.dart';
import 'package:xcross/src/shared/flutter/build/app_extension_builder.dart';
import 'package:xcross/src/shared/flutter/build/build_warnings.dart';
import 'package:xcross/src/shared/flutter/build/internal/runner_binary.dart';
import 'package:xcross/src/shared/flutter/build/ios_bundle_versions.dart';
import 'package:xcross/src/shared/flutter/build/ios_native_assets.dart';
import 'package:xcross/src/shared/flutter/build/plugin_registration.dart';
import 'package:xcross/src/shared/flutter/build/xcode_configuration.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/flutter_version_defines.dart';
import 'package:xcross/src/shared/flutter/models/flutter/dart_defines.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/flutter/models/pubspec_info.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';

@internal
final class FlutterBuildRequest<T extends PlatformHostInterface> {
  factory FlutterBuildRequest({
    required FlutterBuildRuntime<T> runtime,
    required String projectRoot,
    required String bundleId,
    required FlutterBuildOptions options,
    bool swiftPmArtifactJunctionCapability = false,
    bool packageLocalArtifactJunctionCapability = false,
    ArtifactJunctionCapabilityResolver? artifactJunctionCapabilityResolver,
  }) {
    final pubspec = runtime.pubspecs.loadSync(projectRoot);
    return FlutterBuildRequest._(
      runtime: runtime,
      projectRoot: projectRoot,
      pubspec: pubspec,
      versions: runtime.versions.resolve(
        projectRoot,
        buildName: options.buildName,
        buildNumber: options.buildNumber,
        pubspecBuildName: pubspec.buildName,
        pubspecBuildNumber: pubspec.buildNumber,
        baseConfiguration: xcodeBaseConfiguration(options.buildMode),
        flavor: options.flavor,
        sdk: runtime.target.buildPlatform.sdkName,
      ),
      bundleId: bundleId,
      options: options,
      swiftPmArtifactJunctionCapability: swiftPmArtifactJunctionCapability,
      packageLocalArtifactJunctionCapability:
          packageLocalArtifactJunctionCapability,
      artifactJunctionCapabilityResolver: artifactJunctionCapabilityResolver,
    );
  }

  FlutterBuildRequest._({
    required this.runtime,
    required this.projectRoot,
    required this.pubspec,
    required this.versions,
    required this.bundleId,
    required this.options,
    required this.swiftPmArtifactJunctionCapability,
    required this.packageLocalArtifactJunctionCapability,
    required this.artifactJunctionCapabilityResolver,
  });

  final FlutterBuildRuntime<T> runtime;
  final String projectRoot;
  final PubspecInfo pubspec;
  String get appName => pubspec.name;
  final IosBundleVersions versions;
  final String bundleId;
  final FlutterBuildOptions options;
  final bool swiftPmArtifactJunctionCapability;
  final bool packageLocalArtifactJunctionCapability;
  final ArtifactJunctionCapabilityResolver? artifactJunctionCapabilityResolver;
}

@internal
final class FlutterBuildContext<T extends PlatformHostInterface> {
  FlutterBuildContext({
    required this.request,
    required this.flutterRoot,
    this.dartNative = false,
  }) : deploymentTarget = request.runtime.deployments.resolve(
         request.projectRoot,
         platform: request.runtime.target.buildPlatform,
         baseConfiguration: xcodeBaseConfiguration(request.options.buildMode),
         flavor: request.options.flavor,
       ),
       appName = request.appName,
       versions = request.versions,
       dartDefines = _resolveDartDefines(request, flutterRoot);
  final FlutterBuildRequest<T> request;
  final bool dartNative;
  final String flutterRoot;
  final IosDeploymentTarget deploymentTarget;
  final String appName;
  final IosBundleVersions versions;

  /// The build's complete dart-defines ([DartDefines.resolve]), shared by
  /// the kernel, the native-assets assembly and hot reload.
  final List<String> dartDefines;

  /// Coded warnings collected across link and assemble steps of this build.
  late final BuildWarnings warnings = BuildWarnings(runtime.runner.log);

  String get xcodeConfiguration {
    final base = xcodeBaseConfiguration(options.buildMode);
    final path = runtime.projects.findPbxproj(projectRoot);
    return path == null
        ? base
        : runtime.projects
                  .parseFile(path)
                  ?.configurationName(base, options.flavor) ??
              base;
  }

  /// Read the target's `INFOPLIST_FILE` ([targetPlist]), else
  /// `ios/Runner/Info.plist`; null (the pipeline's fallback plist) when the
  /// project has neither. A missing `INFOPLIST_FILE` warns and falls back to
  /// `ios/Runner/Info.plist` rather than the minimal fallback.
  Future<InfoPlistDict?> loadPlistTemplate(String? targetPlist) async {
    final files = runtime.host.fileSystem;
    final runnerPlist = runtime.host.paths.context.join(
      projectRoot,
      'ios',
      'Runner',
      'Info.plist',
    );
    var plistFile = files.file(targetPlist ?? runnerPlist);
    if (targetPlist != null && !plistFile.existsSync()) {
      runtime.runner.log.logWarn(
        'INFOPLIST_FILE $targetPlist does not exist. Using $runnerPlist.',
      );
      plistFile = files.file(runnerPlist);
    }
    if (!plistFile.existsSync()) return null;
    return InfoPlistPipeline.parseBytes(
      await plistFile.readAsBytes(),
      source: plistFile.path,
    );
  }

  static List<String> _resolveDartDefines<T extends PlatformHostInterface>(
    FlutterBuildRequest<T> request,
    String flutterRoot,
  ) {
    final runtime = request.runtime;
    final options = request.options;
    final pubspec = request.pubspec;
    if (pubspec.version case final version?
        when pubspec.appVersion == null &&
            (options.buildName == null || options.buildNumber == null)) {
      runtime.runner.log.logWarn(PubspecInfo.invalidVersionHint(version));
    }
    return DartDefines.resolve(
      options.dartDefines,
      flavor: options.flavor,
      buildName: options.buildName ?? pubspec.buildName,
      buildNumber: options.buildNumber ?? pubspec.buildNumber,
      versionDefines: FlutterVersionDefines.read(runtime.host, flutterRoot),
      environment: (name) => runtime.runner.environmentValue(
        runtime.runner.effectiveEnvironment,
        name,
      ),
    );
  }

  FlutterBuildRuntime<T> get runtime => request.runtime;
  String get projectRoot => request.projectRoot;
  String get bundleId => request.bundleId;
  FlutterBuildOptions get options => request.options;
}

@internal
final class FlutterPodArtifacts {
  const FlutterPodArtifacts({
    required this.products,
    required this.registrant,
    required this.registration,
    required this.bundles,
    required this.resources,
  });
  final PodProducts products;
  final String? registrant;
  final PluginRegistration registration;
  final List<SwiftPmResourceBundle> bundles;
  final List<SwiftPmBundleResource> resources;
}

@internal
final class FlutterCompiledArtifacts {
  const FlutterCompiledArtifacts({
    required this.appFramework,
    required this.nativeAssets,
    this.plugins,
    this.pods,
  });
  final String appFramework;
  final IosNativeAssetsBuildResult nativeAssets;
  final SwiftPmBuildResult? plugins;
  final FlutterPodArtifacts? pods;
}

@internal
final class FlutterLinkedArtifacts {
  const FlutterLinkedArtifacts({
    required this.compiled,
    required this.runner,
    required this.extensions,
  });
  final FlutterCompiledArtifacts compiled;
  final RunnerBinary runner;
  final List<BuiltAppExtension> extensions;
}

@internal
abstract interface class FlutterResolveStep<T extends PlatformHostInterface> {
  Future<FlutterBuildContext<T>> resolve(FlutterBuildRequest<T> request);
}

@internal
abstract interface class FlutterCompileStep<T extends PlatformHostInterface> {
  Future<FlutterCompiledArtifacts> compile();
}

@internal
abstract interface class FlutterLinkStep<T extends PlatformHostInterface> {
  Future<FlutterLinkedArtifacts> link(FlutterCompiledArtifacts compiled);
}

@internal
abstract interface class FlutterAssembleStep<T extends PlatformHostInterface> {
  Future<String> assemble(FlutterLinkedArtifacts linked);
}
