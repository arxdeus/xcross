// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/download/download.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:darwin_sdk_kit/target/shared/ios_target.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/host/shared/flutter/flutter_sdk_host_policy.dart';
import 'package:xcross/src/host/shared/flutter/native_host_tools.dart';
import 'package:xcross/src/shared/apple/app_resource_compiler.dart';
import 'package:xcross/src/shared/apple/build/apple_debug_symbols.dart';
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';
import 'package:xcross/src/shared/apple/build_settings/xcconfig.dart';
import 'package:xcross/src/shared/apple/bundle/adhoc_signature_refresher.dart';
import 'package:xcross/src/shared/apple/xcodeproj/ios_bundle_resources.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/diagnostics/xcross_diagnostics.dart';
import 'package:xcross/src/shared/flutter/build/bundle_entitlements.dart';
import 'package:xcross/src/shared/flutter/build/flutter_aot_snapshotter.dart';
import 'package:xcross/src/shared/flutter/build/flutter_notice_artifact.dart';
import 'package:xcross/src/shared/flutter/build/internal/native_asset_frameworks.dart';
import 'package:xcross/src/shared/flutter/build/internal/native_assets_hook_discovery.dart';
import 'package:xcross/src/shared/flutter/build/ios_app_extensions.dart';
import 'package:xcross/src/shared/flutter/build/ios_bundle_id.dart';
import 'package:xcross/src/shared/flutter/build/ios_engine_cache.dart';
import 'package:xcross/src/shared/flutter/build/ios_plugin_package.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_options_resolver.dart';
import 'package:xcross/src/shared/flutter/flutter_project_resolver.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/project/dart_defines_reader.dart';
import 'package:xcross/src/shared/flutter/project/ios_bundle_versions_resolver.dart';
import 'package:xcross/src/shared/flutter/project/ios_deployment_target_resolver.dart';
import 'package:xcross/src/shared/flutter/project/pubspec_info_reader.dart';
import 'package:xcross/src/shared/packages/package_config_resolver.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shim_renderer.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';
import 'package:xcross/src/shared/swiftpm/product_embedder.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_services.dart';
import 'package:xcross/src/target/shared/flutter/flutter_target_build_policy.dart';

@internal
final class FlutterResolutionConfiguration {
  const FlutterResolutionConfiguration({
    required this.executable,
    this.declarative = false,
    this.root,
    this.environmentRoot,
    this.tool,
    this.launcher,
    this.xcrun,
    this.openAppleMacrosServer,
  });
  final bool declarative;
  final String? root;
  final String? environmentRoot;
  final String? tool;
  final String executable;
  final String? launcher;
  final String? xcrun;
  final String? openAppleMacrosServer;

  /// The subset Apple tool shims and SwiftPM builds use.
  AppleToolResolution get appleTools => AppleToolResolution(
    executable: executable,
    launcher: launcher,
    xcrun: xcrun,
    openAppleMacrosServer: openAppleMacrosServer,
    declarative: declarative,
  );
}

@internal
final class FlutterBuildRuntime<T extends PlatformHostInterface> {
  FlutterBuildRuntime({
    required this.policy,
    required this.hostTools,
    required this.toolShimRenderer,
    required this.sdkHostPolicy,
    required this.runner,
    required this.sdkRepository,
    required this.toolchain,
    required this.plugins,
    required this.downloader,
    required this.resolution,
    required this.commandLineSpiller,
    this.aotCompilers,
  }) {
    if (!identical(target.host, runner.host) ||
        !identical(target.host, sdkRepository.host) ||
        !identical(target.host, toolchain.host) ||
        !identical(target.host, hostTools.host) ||
        !identical(target.host, toolShimRenderer.host) ||
        !identical(policy, plugins.runtime.targetPolicy)) {
      throw ArgumentError(
        'Flutter runtime requires one coherent host instance',
      );
    }
  }
  late final PackageConfigResolver packageConfigs = PackageConfigResolver(
    paths: host.paths.context,
    fileSystem: host.fileSystem,
  );
  late final NativeAssetsHookDiscovery nativeAssetHooks =
      NativeAssetsHookDiscovery(
        fileSystem: host.fileSystem,
        paths: host.paths.context,
        packageConfigs: packageConfigs,
      );
  late final DartDefinesReader defines = DartDefinesReader(
    host.fileSystem,
    host.paths.context,
  );
  late final FlutterBuildOptionsResolver options = FlutterBuildOptionsResolver(
    defines,
  );
  late final FlutterNoticeArtifact notices = FlutterNoticeArtifact(
    fileSystem: host.fileSystem,
    paths: host.paths.context,
  );
  late final AdHocSignatureRefresher signatures = AdHocSignatureRefresher(
    host.fileSystem,
    host.paths.context,
    invalid: (message) => throw FlutterBuildError(message),
  );
  late final RecursiveDirectoryCopier directoryCopier =
      RecursiveDirectoryCopier(
        fileSystem: host.fileSystem,
        paths: host.paths.context,
      );
  late final NativeAssetFrameworks<T> nativeAssetFrameworks =
      NativeAssetFrameworks(
        fileSystem: host.fileSystem,
        paths: host.paths.context,
        runner: runner,
        copier: directoryCopier,
      );
  late final SwiftPmProductEmbedder frameworks = SwiftPmProductEmbedder(
    host.fileSystem,
    host.paths.context,
    copier: directoryCopier,
  );
  late final XcconfigResolver xcconfigs = XcconfigResolver(
    host.fileSystem,
    host.paths.context,
  );
  late final BuildWarnings warnings = BuildWarnings(runner.log);
  late final IosBundleResources resources = IosBundleResources(
    host.fileSystem,
    host.paths.context,
    projects,
    copier: directoryCopier,
  );
  late final AppResourceCompiler resourceCompiler = AppResourceCompiler(
    fileSystem: host.fileSystem,
    paths: host.paths.context,
    log: runner.log,
  );
  late final BundleEntitlements entitlements = BundleEntitlements(
    fileSystem: host.fileSystem,
    paths: host.paths.context,
    projects: projects,
    log: runner.log,
  );
  late final PbxProjectReader projects = PbxProjectReader(
    host.fileSystem,
    host.paths.context,
  );
  late final IosBundleVersionsResolver versions = IosBundleVersionsResolver(
    host.fileSystem,
    projects,
    xcconfigs,
  );
  late final IosBundleId bundleIds = IosBundleId(
    host.fileSystem,
    host.paths.context,
    projects,
  );
  late final IosAppExtensions extensions = IosAppExtensions(
    host.fileSystem,
    host.paths.context,
    projects,
  );

  late final PubspecInfoReader pubspecs = PubspecInfoReader(
    host.fileSystem,
    host.paths.context,
  );
  late final IosDeploymentTargetResolver deployments =
      IosDeploymentTargetResolver(host.fileSystem, host.paths.context);
  late final AppleDebugSymbols<T> debugSymbols = AppleDebugSymbols(
    runner: runner,
    toolchain: toolchain,
  );

  IosTarget<T> get target => policy.target;
  T get host => target.host;
  final ProcessRunner<T> runner;
  final GeneratedPluginsPackage<T> plugins;
  final Downloader downloader;
  final DarwinSdkRepository<T> sdkRepository;
  final DarwinToolchainResolver<T> toolchain;
  final FlutterResolutionConfiguration resolution;
  final CommandLineSpiller commandLineSpiller;

  /// Finds the iOS AOT compiler for profile and release builds; `null` when
  /// this runtime builds debug only.
  final IosAotCompilerLocator? aotCompilers;
  final FlutterTargetBuildPolicy<T> policy;
  final NativeHostTools<T> hostTools;
  final AppleToolShimRenderer<T> toolShimRenderer;
  final FlutterSdkHostPolicy<T> sdkHostPolicy;
  IosEngineCache<T> engineCache(
    String flutterRoot, {
    FlutterBuildMode mode = FlutterBuildMode.debug,
  }) => IosEngineCache(
    downloader: downloader,
    log: runner.log,
    hostTools: hostTools,
    targetPolicy: policy,
    flutterRoot: flutterRoot,
    mode: mode,
  );
  Future<String> resolveFlutterRoot({
    required String projectRoot,
    String? root,
  }) => FlutterProjectResolver(
    this,
  ).resolveFlutterRoot(projectRoot: projectRoot, root: root);
  AppleToolShimResolver<T> get nativeTools => AppleToolShimResolver(
    target,
    runner,
    sdkRepository,
    toolchain,
    hostTools: hostTools,
    executable: resolution.executable,
    launcher: resolution.launcher,
    xcrun: resolution.xcrun,
    openAppleMacrosServer: resolution.openAppleMacrosServer,
    declarative: resolution.declarative,
  );
}
