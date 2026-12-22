// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/swiftpm/artifact_filesystem.dart';
import 'package:xcross/src/shared/swiftpm/errors.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_artifacts.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_compatibility.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_manifest.dart';

@internal
typedef SwiftPmArchiveWriter =
    Future<void> Function(String output, List<String> objects);

@internal
abstract interface class SwiftPmProductLayout {
  String productsDirectory(
    String scratch,
    IosDeploymentTarget target,
    SwiftPmBuildConfiguration configuration, {
    SwiftBuildCompatibility compatibility = SwiftBuildCompatibility.current,
  });
  Future<SwiftPmProductMetadata> readMetadata(
    SwiftPmArtifactFileSystem fileSystem,
    String targetOutputDir, {
    required String productName,
    required String manifestName,
    required String? staticLinkPlanProduct,
    required Set<String> promotedProducts,
    required List<String> resourceBundlePaths,
    required bool hasSwiftModules,
  });
}

@internal
final class SwiftPmProductMetadata {
  const SwiftPmProductMetadata({
    required this.scratchPath,
    required this.modulesPath,
    this.copies = const {},
    this.versions = const {},
    this.linkCommands = const {},
    this.rootPackageManifest,
    this.packages = const [],
    this.archiveObjects = const [],
    this.staticLinkArguments = const [],
    this.moduleMapFiles = const [],
    this.headerSearchPaths = const [],
  });
  final String scratchPath;
  final String? modulesPath;
  final Map<String, List<SwiftPmBundleResource>> copies;
  final Map<String, String> versions;
  final Map<String, Set<String>> linkCommands;
  final String? rootPackageManifest;
  final List<SwiftPmPackageReference> packages;
  final List<String> archiveObjects;
  final List<String> staticLinkArguments;
  final List<String> moduleMapFiles;
  final List<String> headerSearchPaths;
}

@internal
final class NativeProductLayout implements SwiftPmProductLayout {
  const NativeProductLayout();
  @override
  String productsDirectory(
    String scratch,
    IosDeploymentTarget target,
    SwiftPmBuildConfiguration configuration, {
    SwiftBuildCompatibility compatibility = SwiftBuildCompatibility.current,
  }) => p.join(scratch, target.swiftSdkTriple, configuration.directoryName);

  @override
  Future<SwiftPmProductMetadata> readMetadata(
    SwiftPmArtifactFileSystem fileSystem,
    String targetOutputDir, {
    required String productName,
    required String manifestName,
    required String? staticLinkPlanProduct,
    required Set<String> promotedProducts,
    required List<String> resourceBundlePaths,
    required bool hasSwiftModules,
  }) async {
    final scratchPath = p.dirname(p.dirname(targetOutputDir));
    final manifest = fileSystem.file(p.join(scratchPath, manifestName));
    List<String>? staticLinkArguments;
    if (manifest.existsSync()) {
      try {
        final text = await manifest.readAsString();
        if (staticLinkPlanProduct != null) {
          staticLinkArguments = parseSwiftPmStaticLinkArguments(
            text,
            staticLinkPlanProduct,
            p.context,
          );
        }

        if (staticLinkPlanProduct == null || staticLinkArguments != null) {
          final imports = parseSwiftPmClangImports(text);
          return SwiftPmProductMetadata(
            scratchPath: scratchPath,
            modulesPath: p.join(targetOutputDir, 'Modules'),
            staticLinkArguments: staticLinkArguments ?? const [],
            copies: parseSwiftPmResourceCopies(text, p.context),
            versions: parseSwiftPmTargetDeploymentVersions(text),
            linkCommands: parseSwiftPmLinkedTargets(text, p.context),
            moduleMapFiles: imports.moduleMapFiles,
            headerSearchPaths: imports.headerSearchPaths,
            rootPackageManifest: parseSwiftPmRootPackageManifest(
              text,
              p.context,
            ),
          );
        }
      } on FileSystemException {
        // Unreadable: fall back to copying the built bundles as they are.
      }
    }
    if (staticLinkPlanProduct != null) {
      throw SwiftPmError(
        'Missing SwiftPM link plan for $staticLinkPlanProduct in ${manifest.path}',
      );
    }
    return SwiftPmProductMetadata(
      scratchPath: scratchPath,
      modulesPath: p.join(targetOutputDir, 'Modules'),
    );
  }
}

@internal
final class SwiftBuildProductLayout implements SwiftPmProductLayout {
  const SwiftBuildProductLayout();
  @override
  String productsDirectory(
    String scratch,
    IosDeploymentTarget target,
    SwiftPmBuildConfiguration configuration, {
    SwiftBuildCompatibility compatibility = SwiftBuildCompatibility.current,
  }) => SwiftBuildArtifacts.productsDirectory(
    scratch,
    target,
    configuration,
    compatibility: compatibility,
  );

  @override
  Future<SwiftPmProductMetadata> readMetadata(
    SwiftPmArtifactFileSystem fileSystem,
    String targetOutputDir, {
    required String productName,
    required String manifestName,
    required String? staticLinkPlanProduct,
    required Set<String> promotedProducts,
    required List<String> resourceBundlePaths,
    required bool hasSwiftModules,
  }) async {
    final artifacts = SwiftBuildArtifacts(targetOutputDir, fileSystem);
    final metadata = await readSwiftBuildManifest(
      fileSystem,
      targetOutputDir,
      productName: productName,
      staticLinkPlanProduct: staticLinkPlanProduct,
      promotedProducts: promotedProducts,
    );

    if (staticLinkPlanProduct != null && metadata.staticLinkArguments == null) {
      throw MissingSwiftBuildLinkPlan(staticLinkPlanProduct, artifacts.output);
    }
    return SwiftPmProductMetadata(
      scratchPath: artifacts.scratch,
      modulesPath: hasSwiftModules ? targetOutputDir : null,
      archiveObjects: metadata.archiveObjects,
      staticLinkArguments: metadata.staticLinkArguments ?? const [],
      moduleMapFiles: metadata.moduleMapFiles,
      headerSearchPaths: metadata.headerSearchPaths,
      packages: resourceBundlePaths.isEmpty
          ? const []
          : await artifacts.packages(),
      // An empty list preserves the processed bundle without recompiling it.
      copies: {
        for (final path in resourceBundlePaths) p.basename(path): const [],
      },
    );
  }
}
