// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/artifact_destination_publisher.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_binary_artifact_preparer.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_binary_target.dart';

@internal
typedef PrepareSwiftPmBinaryArtifact =
    Future<SwiftPmPreparedBinaryArtifact> Function(
      SwiftPmRemoteBinaryTarget target,
    );
@internal
typedef CreateSwiftPmBinaryAlias =
    Future<void> Function({required String alias, required String target});
@internal
typedef MaterializeSwiftPmBinaryArtifact =
    Future<SwiftPmBinaryArtifactPublication> Function({
      required String source,
      required String destination,
    });

@internal
final class SwiftPmPackageDependency<T extends PlatformHostInterface> {
  const SwiftPmPackageDependency({
    required this.name,
    required this.url,
    required this.identity,
    required this.match,
  });

  final String? name;
  final String url;
  final String identity;
  final String match;
}

@internal
final class SwiftPmBinaryArtifactProvenance<T extends PlatformHostInterface> {
  const SwiftPmBinaryArtifactProvenance({
    required this.packageIdentity,
    required this.target,
    required this.manifestPath,
  });

  final String packageIdentity;
  final SwiftPmRemoteBinaryTarget target;
  final String manifestPath;
}

@internal
final class SwiftPmBinaryAttemptState {
  final Set<String> finalRecovered = {};
  final Set<String> copied = {};
}

/// Build configuration for a SwiftPM cross-compilation invocation.
@internal
enum SwiftPmBuildConfiguration {
  debug('debug', 'debug.yaml'),
  release('release', 'release.yaml');

  const SwiftPmBuildConfiguration(this.directoryName, this.manifestName);

  final String directoryName;
  final String manifestName;
}

/// The products of one SwiftPM build of an aggregate library product.
@internal
final class SwiftPmBuildResult {
  const SwiftPmBuildResult({
    required this.libraryPath,
    required this.dylibPaths,
    required this.modulesDir,
    this.staticLinkArguments = const [],
    this.dynamicProducts = const [],
    this.frameworkPaths = const [],
    this.moduleMapFiles = const [],
    this.headerSearchPaths = const [],
    this.resourceBundlePaths = const [],
    this.resourceBundles = const [],
    this.podResources = const [],
    this.linkedTargets = const {},
  });

  final String libraryPath;
  final List<String> staticLinkArguments;
  final List<String> dylibPaths;

  /// [dylibPaths] as the frameworks the app embeds them as.
  final List<SwiftPmDynamicProduct> dynamicProducts;
  final List<String> frameworkPaths;

  /// Module maps SwiftPM passed as `-fmodule-map-file=` for C/binary targets.
  final List<String> moduleMapFiles;

  /// Public Clang include directories exported to SwiftPM consumers.
  final List<String> headerSearchPaths;

  /// SwiftPM resource bundles (`<Package>_<Target>.bundle`, e.g. package
  /// privacy manifests) that Xcode copies into the application root.
  final List<String> resourceBundlePaths;

  /// [resourceBundlePaths] with the resources SwiftPM's build manifest
  /// copies into each, so they can be copied from their sources as Xcode does.
  final List<SwiftPmResourceBundle> resourceBundles;

  /// Loose CocoaPods resources, destined for the application (not a bundle).
  final List<SwiftPmBundleResource> podResources;

  /// Targets in the static library at [libraryPath], to tell which
  /// [resourceBundles] the image linking it loads. Empty when unknown.
  final Set<String> linkedTargets;
  final String? modulesDir;
}

/// The products of one SwiftPM build of an executable product.
@internal
final class SwiftPmExecutableResult {
  const SwiftPmExecutableResult({
    required this.executablePath,
    required this.dylibPaths,
    required this.modulesPath,
    this.dynamicProducts = const [],
    this.frameworkPaths = const [],
    this.moduleMapFiles = const [],
    this.resourceBundlePaths = const [],
    this.resourceBundles = const [],
  });

  /// The compiled Mach-O executable in the target output directory.
  final String executablePath;
  final List<String> dylibPaths;

  /// [dylibPaths] as the frameworks the app embeds them as.
  final List<SwiftPmDynamicProduct> dynamicProducts;
  final List<String> frameworkPaths;

  /// Module maps SwiftPM passed as `-fmodule-map-file=` for C/binary targets.
  final List<String> moduleMapFiles;

  /// SwiftPM resource bundles (`<Package>_<Target>.bundle`) produced for the
  /// executable and its dependencies.
  final List<String> resourceBundlePaths;

  /// [resourceBundlePaths] with the resources SwiftPM's build manifest
  /// copies into each, so they can be copied from their sources as Xcode does.
  final List<SwiftPmResourceBundle> resourceBundles;
  final String? modulesPath;
}

@internal
typedef ArtifactJunctionCapabilityResolver =
    Future<({bool swiftPmArtifact, bool packageLocalArtifact})> Function();
