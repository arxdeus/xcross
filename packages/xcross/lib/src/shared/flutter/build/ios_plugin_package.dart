// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:crypto/crypto.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/flutter/build/ios_plugins.dart';
import 'package:xcross/src/shared/flutter/cocoapods/prepare_plugins.dart';
import 'package:xcross/src/shared/flutter/swiftpm/flutter_staging.dart';
import 'package:xcross/src/shared/flutter/swiftpm/manifest.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';
import 'package:xcross/src/shared/swiftpm/artifact_copy_policy.dart';
import 'package:xcross/src/shared/swiftpm/artifact_filesystem.dart';
import 'package:xcross/src/shared/swiftpm/artifact_publication_coordinator.dart';
import 'package:xcross/src/shared/swiftpm/artifact_transport.dart';
import 'package:xcross/src/shared/swiftpm/build_execution.dart';
import 'package:xcross/src/shared/swiftpm/checkout.dart';
import 'package:xcross/src/shared/swiftpm/checkout_attributes.dart';
import 'package:xcross/src/shared/swiftpm/checkout_manifest_normalizer.dart';
import 'package:xcross/src/shared/swiftpm/dependency_preparation.dart';
import 'package:xcross/src/shared/swiftpm/errors.dart';
import 'package:xcross/src/shared/swiftpm/foundation.dart';
import 'package:xcross/src/shared/swiftpm/gate_platform.dart';
import 'package:xcross/src/shared/swiftpm/host_policy.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/manifest_dependencies.dart';
import 'package:xcross/src/shared/swiftpm/package_builder.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:xcross/src/shared/swiftpm/runtime.dart';
import 'package:xcross/src/shared/swiftpm/sdk_identity.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_workspace.dart';
import 'package:xcross/src/target/shared/flutter/flutter_target_build_policy.dart';

@internal
const String flutterFrameworkPackageName = 'FlutterFramework';
@internal
const String pluginsProductName = 'FlutterPluginsGenerated';

/// Returns the cached plugins, or null if a rebuild is required.
@internal
Future<SwiftPmBuildResult?> assembleCachedFlutterPlugins({
  required Future<SwiftPmBuildResult> Function() assemble,
  required SwiftPmArtifactFileSystem files,
  required String targetOutputDir,
  required Set<String> promotedProducts,
  required String? nativeManifest,
}) async {
  final archive = files.file(
    p.join(targetOutputDir, 'lib$pluginsProductName.a'),
  );
  if (!archive.existsSync() ||
      await archive.length() == 0 ||
      promotedProducts.any(
        (name) =>
            !files.file(p.join(targetOutputDir, 'lib$name.dylib')).existsSync(),
      ) ||
      (nativeManifest != null && !files.file(nativeManifest).existsSync())) {
    return null;
  }
  try {
    return await assemble();
  } on MissingSwiftBuildLinkPlan catch (error) {
    if (nativeManifest != null ||
        error.product != '${pluginsProductName}LinkPlan') {
      rethrow;
    }
    return null;
  }
}

@internal
List<String> flutterPluginBuildArguments(
  SwiftPmBuildConfiguration configuration,
  SwiftPmHostPolicy hostPolicy,
) => switch (configuration) {
  SwiftPmBuildConfiguration.debug => const [],
  SwiftPmBuildConfiguration.release => [
    '--disable-local-rpath',
    '-Xcc',
    '-Os',
    '-Xcxx',
    '-Os',
    '-Xcc',
    '-g',
    '-Xcxx',
    '-g',
    '-Xswiftc',
    '-Xfrontend',
    '-Xswiftc',
    '-g',
    ...hostPolicy.optimizedDebugInfoArguments,
    '-Xswiftc',
    '-Xlinker',
    '-Xswiftc',
    '-S',
  ],
};

@internal
final class GeneratedPluginsPackage<T extends PlatformHostInterface> {
  GeneratedPluginsPackage(
    FlutterTargetBuildPolicy<T> policy, {
    required http.Client Function() createHttpClient,
    required ProcessRunner<T> runner,
    required DarwinSdkRepository<T> sdkRepository,
    required DarwinToolchainResolver<T> toolchain,
    required AppleToolShimResolver<T> tools,
    required SwiftPmHostPolicy hostPolicy,
    required SwiftPmArtifactFileSystem artifactFileSystem,
    required SwiftPmSdkIdentity sdkIdentity,
    required SwiftPmPublicationCoordinator publicationCoordinator,
    required SwiftPmArchiveTransport transport,
    required SwiftPmArtifactCopyPolicy copyPolicy,
    required SwiftPmBuildExecution<T> buildExecution,
    required SwiftPmDependencyPreparation<T> dependencyPreparation,
    required SwiftPmCheckout<T> checkout,
    required SwiftPmCheckoutAttributes checkoutAttributes,
    required SwiftPmCheckoutManifestNormalizer<T> checkoutManifestNormalizer,
    required SwiftPmFoundation<T> foundation,
    required SwiftPmGatePlatform gatePlatform,
  }) : this.withBuilder(
         policy,
         SwiftPmPackageBuilder<T>(
           SwiftPmRuntime(
             policy,
             runner,
             sdkRepository,
             toolchain,
             tools,
             hostPolicy,
             artifactFileSystem,
             sdkIdentity,
             publicationCoordinator,
             transport,
             copyPolicy,
             buildExecution,
             dependencyPreparation,
             checkout,
             checkoutAttributes,
             checkoutManifestNormalizer,
             foundation,
             gatePlatform,
           ),
         ),
         createHttpClient: createHttpClient,
       );

  /// Builds Flutter plugins through [builder], whose engine must be
  /// configured for [policy].
  GeneratedPluginsPackage.withBuilder(
    FlutterTargetBuildPolicy<T> policy,
    this.builder, {
    required this.createHttpClient,
  }) : staging = FlutterSwiftPmStaging<T>(builder.engine, policy);

  /// The generic SwiftPM build facade the plugins package builds through.
  final SwiftPmPackageBuilder<T> builder;
  final http.Client Function() createHttpClient;
  SwiftPmRuntime<T> get runtime => builder.engine;

  /// Flutter plugin staging (manifest, registrant, overlays, discovery).
  final FlutterSwiftPmStaging<T> staging;

  Future<({bool swiftPmArtifact, bool packageLocalArtifact})>
  resolveArtifactJunctionCapabilities({required SwiftPmWorkspace workspace}) =>
      runtime.artifactCapabilities.resolveArtifactJunctionCapabilities(
        workspace: workspace,
      );

  /// Builds the aggregate archive for native Flutter plugins, adapting
  /// podspec-only packages before SwiftPM staging and fingerprinting.
  ///
  /// [projectRoot]        — Flutter project containing generated packages.
  /// [flutterXcframework] — Path to the real `Flutter.xcframework` (from
  ///                         `IosEngineCache.flutterXcframework`).
  /// [workspace] owns the stable generated-package and scratch directories
  /// reused between builds.
  Future<SwiftPmBuildResult?> build({
    required String projectRoot,
    required SwiftPmWorkspace workspace,
    required List<IosPlugin> plugins,
    required String flutterXcframework,
    required IosDeploymentTarget deploymentTarget,
    SwiftPmBuildConfiguration configuration = SwiftPmBuildConfiguration.debug,
    bool verbose = false,
    bool individualRegistrants = false,
    String? toolchainIdentity,
    String? sdkIdentity,
    bool swiftPmArtifactJunctionCapability = false,
    bool packageLocalArtifactJunctionCapability = false,
    ArtifactJunctionCapabilityResolver? artifactJunctionCapabilityResolver,
  }) => runtime.runner.log.logStep(
    'Building Flutter plugins (Swift Package Manager)',
    () async {
      final outputDir = workspace.packages;
      final prepared = await preparePlugins(
        createHttpClient: createHttpClient,
        plugins: plugins,
        projectRoot: projectRoot,
        workspace: workspace,
        fileSystem: runtime.host.fileSystem,
      );
      final spmPlugins = prepared.plugins;
      if (spmPlugins.isEmpty) return null;
      await runtime.hostPolicy.hostEnvironment();
      final capabilities =
          await artifactJunctionCapabilityResolver?.call() ??
          (
            swiftPmArtifact: swiftPmArtifactJunctionCapability,
            packageLocalArtifact: packageLocalArtifactJunctionCapability,
          );

      runtime.runner.log.logTrace(
        'projectRoot=$projectRoot '
        'spmPlugins=${[for (final plugin in spmPlugins) plugin.name]}',
      );

      final targetOutputDir = builder.targetOutputDirectory(
        workspace,
        deploymentTarget,
        configuration: configuration,
      );
      final pluginIdentities = {
        for (final MapEntry(:key, :value) in flutterPluginSwiftPmIdentities({
          for (final plugin in spmPlugins)
            plugin.name: p.basename(plugin.packageRoot),
        }).entries)
          key.toLowerCase(): value,
      };
      final buildArguments = flutterPluginBuildArguments(
        configuration,
        runtime.hostPolicy,
      );
      final inputs = await staging.discovery.incrementalBuildFingerprint(
        extraSwiftBuildArguments: buildArguments,
        individualRegistrants: individualRegistrants,
        plugins: spmPlugins,
        flutterXcframework: flutterXcframework,
        deploymentTarget: deploymentTarget,
        verbose: verbose,
        toolchainIdentity: toolchainIdentity,
        sdkIdentity: sdkIdentity,
      );
      final interopProductsByPlugin = <String, Set<String>>{};

      var sharesFramework = false;
      for (final plugin in spmPlugins) {
        final manifest = await runtime.artifactFileSystem
            .file(p.join(plugin.swiftPackageDir, 'Package.swift'))
            .readAsString();
        sharesFramework |= SwiftPmManifest.sharesFlutterFramework(
          manifest,
          plugin.name,
        );
        final products = SwiftPmManifestDependencies.dependencyProductNames(
          manifest,
        );
        if (products.isNotEmpty) {
          interopProductsByPlugin[plugin.name] = products;
        }
      }
      final source = runtime.artifactFileSystem.file(
        p.joinAll([
          projectRoot,
          'ios',
          'Flutter',
          'ephemeral',
          'Packages',
          '.packages',
          flutterFrameworkPackageName,
          'Sources',
          flutterFrameworkPackageName,
          '$flutterFrameworkPackageName.swift',
        ]),
      );
      final sharedFrameworkSource = sharesFramework && source.existsSync()
          ? await source.readAsString()
          : null;
      final promotedProducts = <String>{
        if (sharedFrameworkSource != null) flutterFrameworkPackageName,
      };
      for (final product in promotedProducts) {
        pluginIdentities[product.toLowerCase()] = product.toLowerCase();
      }
      var variant = '';
      if (sharedFrameworkSource != null) {
        final manifest = SwiftPmManifest.flutterFrameworkManifest(
          sharedSource: sharedFrameworkSource,
        );
        final digest = sha256.convert(
          utf8.encode('$manifest$sharedFrameworkSource'),
        );
        variant = '$digest:';
      }
      final version = configuration == SwiftPmBuildConfiguration.release
          ? 'static-v10'
          : 'static-v3';
      final backend = runtime.hostPolicy.usesSwiftBuild
          ? 'swiftbuild'
          : 'native';
      final fingerprint =
          '$backend:$version:${configuration.name}:$variant$inputs';
      final fingerprintFile = runtime.artifactFileSystem.file(
        p.join(outputDir, '.xcross-build-fingerprint'),
      );
      final fingerprintMatches =
          fingerprintFile.existsSync() &&
          await fingerprintFile.readAsString() == fingerprint;
      if (fingerprintMatches) {
        final reused = await assembleCachedFlutterPlugins(
          files: runtime.artifactFileSystem,
          targetOutputDir: targetOutputDir,
          promotedProducts: promotedProducts,
          nativeManifest: runtime.hostPolicy.usesSwiftBuild
              ? null
              : p.join(workspace.scratch, configuration.manifestName),
          assemble: () => builder.assemble(
            workspace: workspace,
            productName: pluginsProductName,
            configuration: configuration,
            staticLinkPlanProduct: '${pluginsProductName}LinkPlan',
            deploymentTarget: deploymentTarget,
            packageIdentities: pluginIdentities,
            promotedProducts: promotedProducts,
          ),
        );
        if (reused != null) {
          runtime.runner.log.logTrace('reusing unchanged SwiftPM plugin build');
          return prepared.withResources(reused);
        }
      }
      final targetDirectory = runtime.artifactFileSystem.directory(
        targetOutputDir,
      );
      if (targetDirectory.existsSync()) {
        await targetDirectory.delete(recursive: true);
      }

      final interopTargetCandidates = {
        for (final products in interopProductsByPlugin.values) ...products,
      };

      Future<void> stage() => staging.workspaceStager.writeGeneratedPackages(
        individualRegistrants: individualRegistrants,
        outputDir: outputDir,
        plugins: spmPlugins,
        flutterXcframework: flutterXcframework,
        copyFlutterXcframework: true,
        sharedFrameworkSource: sharedFrameworkSource,
        copyPluginPackages: spmPlugins.map((plugin) => plugin.name).toSet(),
        deploymentTarget: deploymentTarget,
        verbose: verbose,
        scratchPath: workspace.scratch,
        binaryArtifactStore: workspace.binaryArtifactStore,
        binaryArtifactFallback: workspace.binaryArtifactFallback,
        swiftPmArtifactJunctionCapability: capabilities.swiftPmArtifact,
        packageLocalArtifactJunctionCapability:
            capabilities.packageLocalArtifact,
        sourceFallback: runtime.processPolicy.sourceFallbackActive,
      );
      await stage();

      final pluginsDir = p.join(outputDir, 'Plugins');
      final stagedFlutterXcframework = p.join(
        outputDir,
        'Packages',
        flutterFrameworkPackageName,
        'Flutter.xcframework',
      );
      final result = await builder.build(
        workspace: workspace,
        packageDir: pluginsDir,
        productName: pluginsProductName,
        configuration: configuration,
        staticLinkPlanProduct: '${pluginsProductName}LinkPlan',
        extraSwiftBuildArguments: buildArguments,
        // Real `Flutter.framework` (not our FlutterFramework binary-target
        // wrapper). Our own aggregate target resolves `import Flutter` via
        // that wrapper's declared package dependency, but individual
        // third-party plugin targets often don't declare any such dependency
        // in their own Package.swift at all; they rely on Xcode's implicit,
        // project-wide framework search paths to make `import Flutter`
        // resolve (verified against a real published plugin: its manifest
        // lists zero dependencies, yet its Swift source does
        // `import Flutter`). The slice is passed as a build-wide framework
        // search path so `<Flutter/Flutter.h>` resolves for C targets too.
        frameworkSearchPaths: [
          staging.flutterPolicy.selectEngineSlice(stagedFlutterXcframework),
        ],
        deploymentTarget: deploymentTarget,
        interopTargetCandidates: interopTargetCandidates,
        interopConsumers: {
          for (final plugin in spmPlugins)
            p.join(
              outputDir,
              'Packages',
              plugin.name,
              plugin.platformDirectoryName,
              p.basename(plugin.swiftPackageDir),
            ): ?interopProductsByPlugin[plugin.name],
        },
        swiftPmArtifactJunctionCapability: capabilities.swiftPmArtifact,
        packageLocalArtifactJunctionCapability:
            capabilities.packageLocalArtifact,
        consumedProducts: runtime.processPolicy.sourceFallbackActive
            ? await staging.workspaceStager.consumedProducts(outputDir)
            : const {},
        reconcileDependencies: !runtime.processPolicy.sourceFallbackActive
            ? null
            : (scratchPath, consumedProducts) async {
                final reconciled = await staging.workspaceStager
                    .reconcileCheckoutFallbacks(
                      outputDir: outputDir,
                      scratchPath: scratchPath,
                      consumedProducts: consumedProducts,
                    );
                if (reconciled.swiftModules) await stage();
                return SwiftPmManifestDependencies.sameConsumedProducts(
                      reconciled.consumedProducts,
                      consumedProducts,
                    )
                    ? null
                    : reconciled.consumedProducts;
              },
        packageIdentities: pluginIdentities,
        promotedProducts: promotedProducts,
      );
      await runtime.filesystem.writeStable(fingerprintFile.path, fingerprint);
      return prepared.withResources(result);
    },
  );
}
