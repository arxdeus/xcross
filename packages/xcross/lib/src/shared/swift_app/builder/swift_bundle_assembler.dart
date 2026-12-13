// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/bundle/apple_bundle_embedder.dart';
import 'package:xcross/src/shared/apple/bundle/bundle_entitlements_embedder.dart';
import 'package:xcross/src/shared/apple/entitlements/entitlements_resolver.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_resources.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

/// Resolved entitlement dictionary and derived `Info.plist` hand-off metadata.
@internal
final class SwiftResolvedEntitlements {
  const SwiftResolvedEntitlements({
    required this.entitlements,
    required this.plistMetadata,
    required this.appGroups,
  });

  static const empty = SwiftResolvedEntitlements(
    entitlements: {},
    plistMetadata: {},
    appGroups: [],
  );

  final Map<String, Object?> entitlements;
  final Map<String, Object?> plistMetadata;
  final List<String> appGroups;
}

/// Shared `.app` bundle embedding, entitlements metadata synthesis, Swift
/// back-deploy library staging, Mach-O alignment, and target post-sign helper.
@internal
final class SwiftBundleAssembler<T extends PlatformHostInterface> {
  const SwiftBundleAssembler({
    required this.target,
    required this.resources,
    required this.log,
  });

  final SwiftAppTarget<T> target;
  final SwiftBundleResources resources;
  final Log log;

  BundleEntitlementsEmbedder get _entitlements => BundleEntitlementsEmbedder(
    fileSystem: target.host.fileSystem,
    paths: target.host.paths.context,
    log: log,
  );

  AppleBundleEmbedder get _embedder => AppleBundleEmbedder(
    fileSystem: target.host.fileSystem,
    paths: target.host.paths.context,
    copier: RecursiveDirectoryCopier(
      fileSystem: target.host.fileSystem,
      paths: target.host.paths.context,
    ),
    log: log,
  );

  /// Resolves entitlements using [BundleEntitlementsEmbedder] and returns the
  /// expanded entitlement dictionary, App Groups, and `Info.plist` hand-off
  /// entries (`XCrossEntitlements`, `XCrossCapabilities`, and
  /// `XCrossAppGroups`) when [target.embedsEntitlements] is true.
  SwiftResolvedEntitlements resolveEntitlements({
    required String projectRoot,
    required String appName,
    PbxProject? project,
    PbxObject? pbxTarget,
    String configuration = 'Debug',
    SettingExpander? expand,
    String? explicitEntitlementsPath,
    String? declaredSetting,
    List<String> searchFirst = const [],
    bool allowSearchFallback = true,
    Map<String, String> variables = const {},
    String subject = 'the app',
  }) {
    if (!target.embedsEntitlements) return SwiftResolvedEntitlements.empty;
    final resolved = _entitlements.resolve(
      projectRoot: projectRoot,
      appName: appName,
      project: project,
      pbxTarget: pbxTarget,
      configuration: configuration,
      expand: expand,
      explicitEntitlementsPath: explicitEntitlementsPath,
      declaredSetting: declaredSetting,
      searchFirst: searchFirst,
      allowSearchFallback: allowSearchFallback,
      variables: variables,
      subject: subject,
    );
    return SwiftResolvedEntitlements(
      entitlements: resolved.entitlements,
      plistMetadata: resolved.plistMetadata,
      appGroups: resolved.appGroups,
    );
  }

  /// Resolves entitlements and returns extra `Info.plist` entries
  /// (`XCrossEntitlements`, `XCrossCapabilities`, and `XCrossAppGroups`)
  /// when [target.embedsEntitlements] is true.
  Map<String, Object?> resolveEntitlementsPlistMetadata({
    required String projectRoot,
    required String appName,
    PbxProject? project,
    PbxObject? pbxTarget,
    String configuration = 'Debug',
    SettingExpander? expand,
    String? explicitEntitlementsPath,
    String? declaredSetting,
    List<String> searchFirst = const [],
    bool allowSearchFallback = true,
    Map<String, String> variables = const {},
    String subject = 'the app',
  }) => resolveEntitlements(
    projectRoot: projectRoot,
    appName: appName,
    project: project,
    pbxTarget: pbxTarget,
    configuration: configuration,
    expand: expand,
    explicitEntitlementsPath: explicitEntitlementsPath,
    declaredSetting: declaredSetting,
    searchFirst: searchFirst,
    allowSearchFallback: allowSearchFallback,
    variables: variables,
    subject: subject,
  ).plistMetadata;

  /// Copies a dynamic `.framework` directory into `<appPath>/Frameworks/`,
  /// stripping development headers/modules and aligning its Mach-O binary.
  Future<void> copyDynamicFramework(
    String sourceFrameworkDir, {
    required String frameworksDir,
  }) => _embedder.copyDynamicFramework(
    sourceFrameworkDir,
    frameworksDir: frameworksDir,
  );

  /// Copies a standalone `.dylib` into `<appPath>/Frameworks/` and aligns it.
  Future<void> copyDynamicLibrary(
    String dylibPath, {
    required String frameworksDir,
  }) => _embedder.copyDynamicLibrary(dylibPath, frameworksDir: frameworksDir);

  /// Embeds dynamic products, prebuilt frameworks, resource bundles (compiling
  /// nested `.xcassets`/`.xcstrings`/`.xib`), and static framework stubs from a
  /// [SwiftPmBuildResult].
  Future<void> embedSwiftPmBuildResult(
    SwiftPmBuildResult result, {
    required String appPath,
    required String moduleName,
    required String minimumOsVersion,
    required String sdkVersion,
    String? carCacheDirectory,
  }) => _embedSwiftPmArtifacts(
    appPath: appPath,
    libraryPaths: [result.libraryPath, ...result.frameworkPaths],
    dynamicProducts: result.dynamicProducts,
    frameworkPaths: result.frameworkPaths,
    resourceBundles: result.resourceBundles,
    minimumOsVersion: minimumOsVersion,
    sdkVersion: sdkVersion,
    carCacheDirectory: carCacheDirectory,
  );

  /// Embeds dynamic products, prebuilt frameworks, resource bundles (compiling
  /// nested `.xcassets`/`.xcstrings`/`.xib`), and static framework stubs from a
  /// [SwiftPmExecutableResult].
  Future<void> embedSwiftPmExecutableResult(
    SwiftPmExecutableResult result, {
    required String appPath,
    required String moduleName,
    required String minimumOsVersion,
    required String sdkVersion,
    String? frameworksAppPath,
    String? carCacheDirectory,
  }) => _embedSwiftPmArtifacts(
    appPath: appPath,
    frameworksAppPath: frameworksAppPath,
    libraryPaths: [result.executablePath, ...result.frameworkPaths],
    dynamicProducts: result.dynamicProducts,
    frameworkPaths: result.frameworkPaths,
    resourceBundles: result.resourceBundles,
    minimumOsVersion: minimumOsVersion,
    sdkVersion: sdkVersion,
    carCacheDirectory: carCacheDirectory,
  );

  Future<void> embedPodBundles(
    List<SwiftPmResourceBundle> bundles, {
    required String appPath,
    required String minimumOsVersion,
    required String sdkVersion,
    required String carCacheDirectory,
  }) => _embedSwiftPmArtifacts(
    appPath: appPath,
    libraryPaths: const [],
    dynamicProducts: const [],
    frameworkPaths: const [],
    resourceBundles: bundles,
    minimumOsVersion: minimumOsVersion,
    sdkVersion: sdkVersion,
    carCacheDirectory: carCacheDirectory,
  );

  Future<void> _embedSwiftPmArtifacts({
    required String appPath,
    required List<String> libraryPaths,
    required List<SwiftPmDynamicProduct> dynamicProducts,
    required List<String> frameworkPaths,
    required List<SwiftPmResourceBundle> resourceBundles,
    required String minimumOsVersion,
    required String sdkVersion,
    String? frameworksAppPath,
    String? carCacheDirectory,
  }) {
    final paths = target.host.paths.context;
    return _embedder.embedSwiftPm(
      AppleSwiftPmEmbedding(
        libraryPaths: libraryPaths,
        dynamicProducts: dynamicProducts,
        frameworkPaths: frameworkPaths,
        resourceBundles: resourceBundles,
        deploymentTarget: minimumOsVersion,
        sdkName: target.buildPlatform.sdkName,
        sdkVersion: sdkVersion,
        device: target.requiresArm64DeviceCapability,
        carCacheDirectory: carCacheDirectory,
        skipExistingDynamicProducts: frameworksAppPath != null,
        dynamicProductInfoPlist: (product) => swiftPmDynamicProductInfoPlist(
          product,
          deploymentTarget: product.minimumOsVersion ?? minimumOsVersion,
          device: target.requiresArm64DeviceCapability,
        ),
        resourceBundleInfoPlist: (bundle, region) =>
            swiftPmResourceBundleInfoPlist(
              bundle,
              developmentRegion: region,
              deploymentTarget: bundle.minimumOsVersion ?? minimumOsVersion,
              device: target.requiresArm64DeviceCapability,
              paths: paths,
            ),
      ),
      appPath: appPath,
      frameworksAppPath: frameworksAppPath,
    );
  }

  /// Embeds Swift back-deploy libraries needed by [executableName] AND any
  /// embedded `.appex` extension binaries, aligns all Mach-O binaries in
  /// [appPath], embeds ad-hoc entitlements when [target.embedsEntitlements],
  /// and runs [target.postAssembleSign].
  Future<void> finalizeAppBundle({
    required String appPath,
    required String executableName,
    required String bundleId,
    required String sdkPath,
    Map<String, Map<String, Object?>> bundleEntitlements = const {},
  }) async {
    await _embedder.embedSwiftBackDeployLibraries(
      appPath: appPath,
      executableName: executableName,
      sdkName: target.buildPlatform.sdkName,
      sdkPath: sdkPath,
      warn: log.logWarn,
    );
    await _embedder.alignAllMachOs(appPath, executableName: executableName);
    if (target.embedsEntitlements && bundleEntitlements.isNotEmpty) {
      await _entitlements.embedMap(bundleEntitlements, appPath: appPath);
    }
    await target.postAssembleSign(appPath, bundleId: bundleId, log: log);
  }
}
