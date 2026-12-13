// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/app_resource_compiler.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/bundle/apple_resource_stager.dart';

/// Compiled/staged resource metadata returned by [SwiftBundleResources].
@internal
final class SwiftCompiledResources {
  const SwiftCompiledResources({this.assetCatalogResult, this.copiedCount = 0});

  final AppResourceResult? assetCatalogResult;
  final int copiedCount;
}

/// Pure-Dart compiler and stager for iOS `.xcassets`, `.xcstrings`, `.xib`,
/// LaunchScreen `.storyboard`, localized `.lproj`, and verbatim resources.
@internal
final class SwiftBundleResources {
  const SwiftBundleResources({
    required this.fileSystem,
    required this.paths,
    required this.log,
  });

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final Log log;

  AppleResourceStager get _stager =>
      AppleResourceStager(fileSystem: fileSystem, paths: paths, log: log);

  /// Compiles and stages all [resourcePaths] (and optional [verbatimResources]
  /// from `xcross_project.yaml`) into [bundleDir].
  Future<SwiftCompiledResources> compileAndStage({
    required List<String> resourcePaths,
    required String bundleDir,
    required String moduleName,
    required String minimumOsVersion,
    String? appIconName,
    List<String> alternateAppIconNames = const [],
    bool includeAllAppIcons = false,
    String? accentColorName,
    String? launchStoryboardName,
    Set<AssetIdiom> deviceFamilies = const {AssetIdiom.iphone},
    String? carCacheDirectory,
    String? projectRoot,
    List<String> verbatimResources = const [],
  }) async {
    final result = await _stager.compileAndStage(
      resourcePaths: resourcePaths,
      bundleDir: bundleDir,
      moduleName: moduleName,
      minimumOsVersion: minimumOsVersion,
      appIconName: appIconName,
      alternateAppIconNames: alternateAppIconNames,
      includeAllAppIcons: includeAllAppIcons,
      accentColorName: accentColorName,
      launchStoryboardName: launchStoryboardName,
      deviceFamilies: deviceFamilies,
      carCacheDirectory: carCacheDirectory,
      projectRoot: projectRoot,
      verbatimResources: verbatimResources,
    );
    return SwiftCompiledResources(
      assetCatalogResult: result.assetCatalogResult,
      copiedCount: result.copiedCount,
    );
  }

  /// Compiles any uncompiled `.xcassets`, `.xcstrings`, or `.xib` files inside
  /// a copied SwiftPM resource `.bundle` directory.
  Future<void> compileNestedResourceBundle(
    String resourceBundleDir, {
    required String moduleName,
    required String minimumOsVersion,
    String? carCacheDirectory,
  }) => _stager.compileNestedResourceBundle(
    resourceBundleDir,
    moduleName: moduleName,
    minimumOsVersion: minimumOsVersion,
    carCacheDirectory: carCacheDirectory,
  );
}
