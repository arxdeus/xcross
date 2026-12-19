// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/swiftpm/build_driver.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/open_apple_macros.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/runtime.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_artifacts.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_workspace.dart';
import 'package:xcross/src/target/shared/swiftpm/swiftpm_target_policy.dart';

/// Builds a Swift package for an iOS target and assembles its products.
///
/// Flutter's generated plugins package and Compose's SwiftUI host packages
/// stage an aggregate `Package.swift` (declaring a library product
/// named `productName`) and build through [build]. Standalone SwiftPM
/// apps and app extensions build executable products directly through
/// [buildExecutable].
@internal
final class SwiftPmPackageBuilder<T extends PlatformHostInterface> {
  SwiftPmPackageBuilder(this.engine);

  /// The configured SwiftPM services for [policy].
  final SwiftPmRuntime<T> engine;

  SwiftPmTargetPolicy<T> get policy => engine.targetPolicy;

  /// The stable per-project workspace (`~/.cache/xcross/swiftpm/<hash>`, or
  /// under `XCROSS_CACHE_DIR`) for [projectRoot] on this target.
  SwiftPmWorkspace workspaceFor(
    String projectRoot, {
    Map<String, String>? environment,
  }) => SwiftPmWorkspace.forProject(
    projectRoot,
    policy: policy,
    environment: environment,
  );

  /// SwiftPM's output directory for [deploymentTarget] and [configuration]
  /// in [workspace].
  String targetOutputDirectory(
    SwiftPmWorkspace workspace,
    IosDeploymentTarget deploymentTarget, {
    SwiftPmBuildConfiguration configuration = SwiftPmBuildConfiguration.debug,
  }) => engine.hostPolicy.usesSwiftBuild
      ? SwiftBuildArtifacts.productsDirectory(
          workspace.scratch,
          deploymentTarget,
          configuration,
        )
      : p.join(
          workspace.scratch,
          deploymentTarget.swiftSdkTriple,
          configuration.directoryName,
        );

  /// SwiftPM's debug output directory for [deploymentTarget] in [workspace].
  String targetDebugDirectory(
    SwiftPmWorkspace workspace,
    IosDeploymentTarget deploymentTarget,
  ) => targetOutputDirectory(workspace, deploymentTarget);

  /// Resolves and builds the package in [packageDir], then assembles the
  /// library products of [productName].
  ///
  /// [frameworkSearchPaths] are passed to every Swift and C target as
  /// `-F`, reproducing Xcode's project-wide framework search paths.
  /// [packageIdentities] maps staged SwiftPM identities to the ones Xcode
  /// would use, for resource bundle identifiers.
  Future<SwiftPmBuildResult> build({
    required SwiftPmWorkspace workspace,
    required String packageDir,
    required String productName,
    required IosDeploymentTarget deploymentTarget,
    String? staticLinkPlanProduct,
    Set<String> promotedProducts = const {},
    SwiftPmBuildConfiguration configuration = SwiftPmBuildConfiguration.debug,
    List<String> frameworkSearchPaths = const [],
    Set<String> interopTargetCandidates = const {},
    Map<String, Set<String>> interopConsumers = const {},
    bool swiftPmArtifactJunctionCapability = false,
    bool packageLocalArtifactJunctionCapability = false,
    Map<String, Set<String>> consumedProducts = const {},
    SwiftPmDependencyReconciler? reconcileDependencies,
    Map<String, String> packageIdentities = const {},
    bool allowModuleWarmup = true,
    List<String> extraSwiftBuildArguments = const [],
  }) async {
    await engine.buildDriver.runSwiftBuild(
      workspace: workspace,
      packageDir: packageDir,
      scratchPath: workspace.scratch,
      productName: productName,
      frameworkSearchPaths: frameworkSearchPaths,
      deploymentTarget: deploymentTarget,
      configuration: configuration,
      allowModuleWarmup: allowModuleWarmup,
      extraSwiftBuildArguments: [
        // Swift Build needs both products to supply the static link flags.
        if (staticLinkPlanProduct != null &&
            !engine.hostPolicy.usesSwiftBuild) ...[
          '--product',
          productName,
        ],
        ...extraSwiftBuildArguments,
      ],
      interopTargetCandidates: interopTargetCandidates,
      interopConsumers: interopConsumers,
      swiftPmArtifactJunctionCapability: swiftPmArtifactJunctionCapability,
      packageLocalArtifactJunctionCapability:
          packageLocalArtifactJunctionCapability,
      consumedProducts: consumedProducts,
      reconcileDependencies: reconcileDependencies,
    );
    final result = await assemble(
      workspace: workspace,
      productName: productName,
      deploymentTarget: deploymentTarget,
      configuration: configuration,
      packageIdentities: packageIdentities,
      staticLinkPlanProduct: staticLinkPlanProduct,
      promotedProducts: promotedProducts,
    );
    return result;
  }

  /// Resolves and builds executable [productName] from [packageDir], then
  /// collects the compiled Mach-O executable and its sibling frameworks,
  /// dynamic products, resource bundles, and Swift modules.
  Future<SwiftPmExecutableResult> buildExecutable({
    required SwiftPmWorkspace workspace,
    required String packageDir,
    required String productName,
    required IosDeploymentTarget deploymentTarget,
    String? executableName,
    SwiftPmBuildConfiguration configuration = SwiftPmBuildConfiguration.debug,
    List<String> frameworkSearchPaths = const [],
    Set<String> interopTargetCandidates = const {},
    Map<String, Set<String>> interopConsumers = const {},
    bool swiftPmArtifactJunctionCapability = false,
    bool packageLocalArtifactJunctionCapability = false,
    Map<String, Set<String>> consumedProducts = const {},
    SwiftPmDependencyReconciler? reconcileDependencies,
    Map<String, String> packageIdentities = const {},
    bool allowModuleWarmup = true,
    List<String> extraLinkerArguments = const [],
    List<String> extraSwiftBuildArguments = const [],
  }) async {
    await engine.buildDriver.runSwiftBuild(
      workspace: workspace,
      packageDir: packageDir,
      scratchPath: workspace.scratch,
      productName: productName,
      frameworkSearchPaths: frameworkSearchPaths,
      deploymentTarget: deploymentTarget,
      configuration: configuration,
      allowModuleWarmup: allowModuleWarmup,
      executableProduct: true,
      extraLinkerArguments: extraLinkerArguments,
      extraSwiftBuildArguments: extraSwiftBuildArguments,
      interopTargetCandidates: interopTargetCandidates,
      interopConsumers: interopConsumers,
      swiftPmArtifactJunctionCapability: swiftPmArtifactJunctionCapability,
      packageLocalArtifactJunctionCapability:
          packageLocalArtifactJunctionCapability,
      consumedProducts: consumedProducts,
      reconcileDependencies: reconcileDependencies,
    );
    final result = await assembleExecutable(
      workspace: workspace,
      productName: productName,
      executableName: executableName,
      deploymentTarget: deploymentTarget,
      configuration: configuration,
      packageIdentities: packageIdentities,
    );
    return result;
  }

  /// The OpenAppleMacros compiler plugin server for a `swiftc` invocation
  /// that does not go through `swift build`, such as Compose's SwiftUI
  /// Runner.
  ///
  /// [swiftc] is the compiler that will expand the macros: its own plugin
  /// directory is the one passed alongside the server. A source fallback
  /// build uses the `swift build` beside it, so the server matches that
  /// toolchain, and shares the cache Flutter's SwiftPM builds use.
  /// [sdkPath] is the `-sdk` the compile uses, whose platform may carry
  /// Apple's own plugins for the modules the server does not implement.
  Future<OpenAppleMacrosBuild> macroServer({
    required String projectRoot,
    required String swiftc,
    String? sdkPath,
    Map<String, String>? environment,
  }) {
    final paths = engine.host.paths;
    final swiftBuild = paths.context.join(
      paths.context.dirname(swiftc),
      paths.executableName(engine.hostPolicy.buildTool),
    );
    return engine.macroServer.ensure(
      cacheRoot: workspaceFor(projectRoot, environment: environment).cacheRoot,
      swiftDriver: SwiftToolCommand(swiftc),
      swiftBuild: SwiftToolCommand(swiftBuild, engine.hostPolicy.buildPrefix),
      sdkPath: sdkPath,
      environment: environment,
    );
  }

  /// Collects the library products of an earlier build of [productName]
  /// without rebuilding, for callers that cache builds by fingerprint.
  Future<SwiftPmBuildResult> assemble({
    required SwiftPmWorkspace workspace,
    required String productName,
    required IosDeploymentTarget deploymentTarget,
    String? staticLinkPlanProduct,
    Set<String> promotedProducts = const {},
    SwiftPmBuildConfiguration configuration = SwiftPmBuildConfiguration.debug,
    Map<String, String> packageIdentities = const {},
  }) => engine.assembly.discoverAndRewriteDylibs(
    targetOutputDirectory(
      workspace,
      deploymentTarget,
      configuration: configuration,
    ),
    productName: productName,
    configuration: configuration,
    manifestName: configuration.manifestName,
    swiftBuild: engine.hostPolicy.usesSwiftBuild,
    packageIdentities: packageIdentities,
    staticLinkPlanProduct: staticLinkPlanProduct,
    promotedProducts: promotedProducts,
  );

  /// Collects the executable and artifacts of an earlier build of
  /// [productName] without rebuilding.
  Future<SwiftPmExecutableResult> assembleExecutable({
    required SwiftPmWorkspace workspace,
    required String productName,
    required IosDeploymentTarget deploymentTarget,
    String? executableName,
    SwiftPmBuildConfiguration configuration = SwiftPmBuildConfiguration.debug,
    Map<String, String> packageIdentities = const {},
  }) => engine.assembly.discoverExecutable(
    targetOutputDirectory(
      workspace,
      deploymentTarget,
      configuration: configuration,
    ),
    productName: productName,
    executableName: executableName,
    configuration: configuration,
    manifestName: configuration.manifestName,
    swiftBuild: engine.hostPolicy.usesSwiftBuild,
    packageIdentities: packageIdentities,
  );
}
