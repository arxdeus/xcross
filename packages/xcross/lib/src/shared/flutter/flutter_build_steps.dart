// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/flutter/build/app_extension_builder.dart';
import 'package:xcross/src/shared/flutter/build/build_warnings.dart';
import 'package:xcross/src/shared/flutter/build/internal/runner_binary.dart';
import 'package:xcross/src/shared/flutter/build/ios_bundle_versions.dart';
import 'package:xcross/src/shared/flutter/build/ios_native_assets.dart';
import 'package:xcross/src/shared/flutter/build/xcode_configuration.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/flutter_version_defines.dart';
import 'package:xcross/src/shared/flutter/models/flutter/dart_defines.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/flutter/models/pubspec_info.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';

@internal
final class FlutterBuildRequest<T extends PlatformHostInterface> {
  FlutterBuildRequest({
    required this.runtime,
    required this.projectRoot,
    required this.bundleId,
    required this.options,
    this.swiftPmArtifactJunctionCapability = false,
    this.packageLocalArtifactJunctionCapability = false,
    this.artifactJunctionCapabilityResolver,
  }) : appName = runtime.pubspecs.loadSync(projectRoot).name,
       versions = runtime.versions.resolve(
         projectRoot,
         buildName: options.buildName,
         buildNumber: options.buildNumber,
         baseConfiguration: xcodeBaseConfiguration(options.buildMode),
         flavor: options.flavor,
       );
  final FlutterBuildRuntime<T> runtime;
  final String projectRoot;
  final String appName;
  final IosBundleVersions versions;
  final String bundleId;
  final FlutterBuildOptions options;
  final bool swiftPmArtifactJunctionCapability;
  final bool packageLocalArtifactJunctionCapability;
  final ArtifactJunctionCapabilityResolver? artifactJunctionCapabilityResolver;
}

@internal
final class FlutterBuildContext<T extends PlatformHostInterface> {
  FlutterBuildContext({required this.request, required this.flutterRoot})
    : deploymentTarget = request.runtime.deployments.resolve(
        request.projectRoot,
        platform: request.runtime.target.buildPlatform,
      ),
      appName = request.appName,
      versions = request.versions,
      dartDefines = _resolveDartDefines(request, flutterRoot);
  final FlutterBuildRequest<T> request;
  final String flutterRoot;
  final IosDeploymentTarget deploymentTarget;
  final String appName;
  final IosBundleVersions versions;

  /// The build's complete dart-defines ([DartDefines.resolve]), shared by
  /// the kernel, the native-assets assembly and hot reload.
  final List<String> dartDefines;

  /// Coded warnings collected across link and assemble steps of this build.
  late final BuildWarnings warnings = BuildWarnings(runtime.runner.log);

  static List<String> _resolveDartDefines<T extends PlatformHostInterface>(
    FlutterBuildRequest<T> request,
    String flutterRoot,
  ) {
    final runtime = request.runtime;
    final options = request.options;
    final pubspec = runtime.pubspecs.loadSync(request.projectRoot);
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
final class FlutterCompiledArtifacts {
  const FlutterCompiledArtifacts({
    required this.appFramework,
    required this.nativeAssets,
    this.plugins,
  });
  final String appFramework;
  final IosNativeAssetsBuildResult nativeAssets;
  final SwiftPmBuildResult? plugins;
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
