// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:async';
import 'dart:io';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/file_system_inspection.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/apple/app_resource_compiler.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog_reader.dart';
import 'package:xcross/src/shared/apple/bundle/apple_materialized_copy.dart';
import 'package:xcross/src/shared/apple/entitlements/entitlements_resolver.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';
import 'package:xcross/src/shared/apple/interface_builder/xib_compiler.dart';
import 'package:xcross/src/shared/apple/launch_screen/launch_screen_assets.dart';
import 'package:xcross/src/shared/apple/localization/xcstrings_compiler.dart';
import 'package:xcross/src/shared/apple/xcodeproj/ios_bundle_resources.dart';
import 'package:xcross/src/shared/errors/errors.dart';

/// Compiled/staged resource metadata returned by [AppleResourceStager].
@internal
final class AppleStagedResources {
  const AppleStagedResources({this.assetCatalogResult, this.copiedCount = 0});

  final AppResourceResult? assetCatalogResult;
  final int copiedCount;
}

/// Pure-Dart compiler and stager for Apple bundle `.xcassets`, `.xcstrings`,
/// `.xib`, LaunchScreen `.storyboard`, localized `.lproj`, and verbatim
/// resources across Swift/Xcode, Compose, and Flutter targets.
@internal
final class AppleResourceStager {
  const AppleResourceStager({
    required this.fileSystem,
    required this.paths,
    this.log,
    this.onWarn,
  });

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final Log? log;
  final void Function(String message)? onWarn;

  void _warn(String message) {
    if (onWarn case final callback?) {
      callback(message);
    } else {
      log?.logWarn(message);
    }
  }

  /// Compiles and stages all [resourcePaths] (and optional [verbatimResources])
  /// into [bundleDir].
  Future<AppleStagedResources> compileAndStage({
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
    fileSystem.directory(bundleDir).createSync(recursive: true);

    final catalogs = <String>[];
    final xcstringsFiles = <String>[];
    final xibFiles = <String>[];
    final storyboards = <String>[];
    final plainResources = <String>[];
    final seen = <String>{};

    for (final rawPath in resourcePaths) {
      final normalized = paths.normalize(rawPath);
      if (!seen.add(normalized)) continue;
      if (!_exists(normalized)) {
        _warn('Missing resource path skipped: $normalized');
        continue;
      }

      final ext = paths.extension(normalized).toLowerCase();
      switch (ext) {
        case '.xcassets':
          catalogs.add(normalized);
        case '.xcstrings':
          xcstringsFiles.add(normalized);
        case '.xib':
          xibFiles.add(normalized);
        case '.storyboard':
          storyboards.add(normalized);
        case '.metal':
          _warn(
            'Skipping Metal shader ${paths.basename(normalized)}: compiling '
            '.metal shaders requires Apple Xcode Metal compiler tools.',
          );
        case '.xcdatamodeld' || '.xcdatamodel' || '.xcmappingmodel':
          _warn(
            'Skipping Core Data model ${paths.basename(normalized)}: '
            'compiling Core Data models requires Apple momc.',
          );
        case '.mlmodel' || '.mlpackage':
          _warn(
            'Skipping CoreML model ${paths.basename(normalized)}: '
            'compiling CoreML models requires Apple coremlc.',
          );
        default:
          plainResources.add(normalized);
      }
    }

    final resolvedLaunchStoryboard = _selectLaunchStoryboard(
      storyboards,
      launchStoryboardName: launchStoryboardName,
    );
    for (final storyboard in storyboards) {
      if (storyboard == resolvedLaunchStoryboard) continue;
      _warn(
        'Skipping UI storyboard ${paths.basename(storyboard)}: compiling '
        'non-launch .storyboard files requires Apple ibtool.',
      );
    }

    AppResourceResult? assetResult;
    if (catalogs.isNotEmpty || resolvedLaunchStoryboard != null) {
      assetResult =
          await AppResourceCompiler(
            fileSystem: fileSystem,
            paths: paths,
            log: log,
            onWarn: onWarn,
          ).compileResources(
            bundleDir: bundleDir,
            catalogs: catalogs,
            deploymentTarget: minimumOsVersion,
            appIconName: appIconName,
            alternateAppIconNames: alternateAppIconNames,
            includeAllAppIcons: includeAllAppIcons,
            accentColorName: accentColorName,
            launchStoryboard: resolvedLaunchStoryboard,
            deviceFamilies: deviceFamilies,
            carCacheDirectory: carCacheDirectory,
          );
      if (resolvedLaunchStoryboard != null && !assetResult.storyboardCompiled) {
        _warn(
          'Could not compile launch storyboard '
          '${paths.basename(resolvedLaunchStoryboard)}; falling back to '
          'synthesized UILaunchScreen keys where supported.',
        );
      }
    }

    var copiedCount = 0;
    if (xcstringsFiles.isNotEmpty) {
      copiedCount += await _compileXcstrings(
        xcstringsFiles,
        bundleDir: bundleDir,
      );
    }
    if (xibFiles.isNotEmpty) {
      copiedCount += await _compileXibs(
        xibFiles,
        bundleDir: bundleDir,
        moduleName: moduleName,
        minimumOsVersion: minimumOsVersion,
      );
    }

    for (final resPath in plainResources) {
      await _copyLocalizedOrPlainResource(resPath, bundleDir: bundleDir);
      copiedCount++;
    }

    if (verbatimResources.isNotEmpty) {
      final root = projectRoot ?? paths.current;
      for (final rawEntry in verbatimResources) {
        final segments = AppleMaterializedCopy.splitMixedPath(rawEntry);
        final resolved = paths.isAbsolute(rawEntry)
            ? rawEntry
            : paths.joinAll([root, ...segments]);
        await _copyVerbatimEntry(resolved, bundleDir: bundleDir);
        copiedCount++;
      }
    }

    return AppleStagedResources(
      assetCatalogResult: assetResult,
      copiedCount: copiedCount,
    );
  }

  /// Compiles the uncompiled `.xcassets`, `.xcstrings`, `.xib`, and launch
  /// storyboard collected by [IosBundleResources.stage] into [bundleDir].
  Future<AppResourceResult?> compileXcodeResources({
    required StagedIosResources staged,
    required String bundleDir,
    required InfoPlistDict infoPlist,
    required String deploymentTarget,
    required String moduleName,
    String? appIconName,
    List<String> alternateAppIconNames = const [],
    bool includeAllAppIcons = false,
    String? accentColorName,
    List<String> fallbackCatalogs = const [],
    String? carCacheDirectory,
    bool warnUncompiledStoryboards = false,
    bool compileEmptyResourceResult = false,
  }) async {
    final launchName = AppResourceCompiler.launchStoryboardNameOfDict(
      infoPlist,
    );
    final launchStoryboard = launchName == null
        ? null
        : staged.storyboard(launchName, paths);
    if (warnUncompiledStoryboards) {
      for (final storyboard in staged.storyboards) {
        if (storyboard == launchStoryboard) continue;
        _warn('Skipping uncompiled storyboard: $storyboard');
      }
    }

    final catalogs = staged.assetCatalogs.isNotEmpty
        ? staged.assetCatalogs
        : fallbackCatalogs;

    LaunchScreenAssets.warningsForDict(
      infoPlist: infoPlist,
      catalogs: catalogs,
      reader: AssetCatalogReader(fileSystem, paths),
    ).forEach(_warn);

    AppResourceResult? result;
    if (compileEmptyResourceResult ||
        catalogs.isNotEmpty ||
        launchStoryboard != null) {
      result =
          await AppResourceCompiler(
            fileSystem: fileSystem,
            paths: paths,
            log: log,
            onWarn: onWarn,
          ).compileResources(
            bundleDir: bundleDir,
            catalogs: catalogs,
            deploymentTarget: deploymentTarget,
            appIconName: appIconName,
            alternateAppIconNames: alternateAppIconNames,
            includeAllAppIcons: includeAllAppIcons,
            accentColorName: accentColorName,
            launchStoryboard: launchStoryboard,
            deviceFamilies: AppResourceCompiler.deviceFamiliesOfValue(
              infoPlist['UIDeviceFamily'],
            ),
            carCacheDirectory: carCacheDirectory,
          );
    }

    if (staged.xcstringsFiles.isNotEmpty) {
      await _compileXcstrings(staged.xcstringsFiles, bundleDir: bundleDir);
    }
    if (staged.xibFiles.isNotEmpty) {
      await _compileXibs(
        staged.xibFiles,
        bundleDir: bundleDir,
        moduleName: moduleName,
        minimumOsVersion: deploymentTarget,
      );
    }
    return result;
  }

  /// Compiles any uncompiled `.xcassets`, `.xcstrings`, or `.xib` files inside
  /// a copied SwiftPM resource `.bundle` directory.
  Future<void> compileNestedResourceBundle(
    String resourceBundleDir, {
    required String moduleName,
    required String minimumOsVersion,
    String? carCacheDirectory,
  }) async {
    final rootDir = fileSystem.directory(resourceBundleDir);
    if (!rootDir.existsSync()) return;

    final catalogs = <String>[];
    final xcstringsFiles = <String>[];
    final xibFiles = <String>[];

    void scan(String logicalDir) {
      final children =
          fileSystem.directory(logicalDir).listSync(followLinks: false).toList()
            ..sort(
              (a, b) =>
                  paths.basename(a.path).compareTo(paths.basename(b.path)),
            );
      for (final entry in children) {
        final name = paths.basename(entry.path);
        final entryPath = paths.join(logicalDir, name);
        final ext = paths.extension(name).toLowerCase();
        if (entry is Directory) {
          if (ext == '.xcassets') {
            catalogs.add(entryPath);
          } else {
            scan(entryPath);
          }
        } else if (entry is File) {
          if (ext == '.xcstrings') {
            xcstringsFiles.add(entryPath);
          } else if (ext == '.xib') {
            xibFiles.add(entryPath);
          }
        }
      }
    }

    scan(resourceBundleDir);

    if (catalogs.isNotEmpty) {
      await AppResourceCompiler(
        fileSystem: fileSystem,
        paths: paths,
        log: log,
        onWarn: onWarn,
      ).compileResources(
        bundleDir: resourceBundleDir,
        catalogs: catalogs,
        deploymentTarget: minimumOsVersion,
        carCacheDirectory: carCacheDirectory,
      );
      for (final catalog in catalogs) {
        final dir = fileSystem.directory(catalog);
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      }
    }

    if (xcstringsFiles.isNotEmpty) {
      await _compileXcstrings(
        xcstringsFiles,
        bundleDir: resourceBundleDir,
        deleteSourceOnSuccess: true,
      );
    }

    if (xibFiles.isNotEmpty) {
      await _compileXibs(
        xibFiles,
        bundleDir: resourceBundleDir,
        moduleName: moduleName,
        minimumOsVersion: minimumOsVersion,
        deleteSourceOnSuccess: true,
      );
    }
  }

  Future<int> _compileXcstrings(
    List<String> files, {
    required String bundleDir,
    bool deleteSourceOnSuccess = false,
  }) async {
    var generatedCount = 0;
    final compiler = XcstringsCompiler(fileSystem: fileSystem, paths: paths);
    for (final file in files) {
      final result = await compiler.compileFile(
        xcstringsPath: file,
        outputDirectory: bundleDir,
        tableName: paths.basenameWithoutExtension(file),
      );
      for (final warning in result.warnings) {
        _warn(warning);
      }
      generatedCount += result.generatedFiles.length;
      if (deleteSourceOnSuccess) {
        final source = fileSystem.file(file);
        if (source.existsSync()) source.deleteSync();
      }
    }
    return generatedCount;
  }

  Future<int> _compileXibs(
    List<String> files, {
    required String bundleDir,
    required String moduleName,
    required String minimumOsVersion,
    bool deleteSourceOnSuccess = false,
  }) async {
    var compiledCount = 0;
    const compiler = XibCompiler();
    for (final xibPath in files) {
      final ok = await _compileXibIntoBundle(
        xibPath,
        bundleDir: bundleDir,
        compiler: compiler,
        moduleName: moduleName,
        minimumOsVersion: minimumOsVersion,
      );
      if (ok) {
        compiledCount++;
        if (deleteSourceOnSuccess) {
          final source = fileSystem.file(xibPath);
          if (source.existsSync()) source.deleteSync();
        }
      }
    }
    return compiledCount;
  }

  Future<bool> _compileXibIntoBundle(
    String xibPath, {
    required String bundleDir,
    required XibCompiler compiler,
    required String moduleName,
    required String minimumOsVersion,
  }) async {
    final xml = await fileSystem.file(xibPath).readAsString();
    final result = compiler.compile(
      xml,
      module: moduleName,
      deploymentTarget: minimumOsVersion,
    );
    final nib = result.nib;
    if (nib == null) {
      _warn(
        'Skipping unsupported .xib ${paths.basename(xibPath)}: '
        '${result.unsupported.join('; ')}',
      );
      return false;
    }
    final destDir = _localizedDestinationDir(xibPath, bundleDir);
    fileSystem.directory(destDir).createSync(recursive: true);
    final nibPath = paths.join(
      destDir,
      '${paths.basenameWithoutExtension(xibPath)}.nib',
    );
    await fileSystem.file(nibPath).writeAsBytes(nib, flush: true);
    return true;
  }

  Future<void> _copyLocalizedOrPlainResource(
    String sourcePath, {
    required String bundleDir,
  }) async {
    final destDir = _localizedDestinationDir(sourcePath, bundleDir);
    final name = paths.basename(sourcePath);
    final destPath = paths.join(destDir, name);
    final type = fileSystem.typeSync(sourcePath);

    if (type == FileSystemEntityType.directory) {
      await AppleMaterializedCopy.copyDirectory(
        sourcePath,
        destPath,
        fileSystem: fileSystem,
        paths: paths,
        log: log,
        warn: onWarn,
      );
      return;
    }

    if (paths.extension(name).toLowerCase() == '.plist') {
      await _copyOrConvertPlistResource(sourcePath, destPath);
      return;
    }

    await AppleMaterializedCopy.copyFile(
      sourcePath,
      destPath,
      fileSystem: fileSystem,
      paths: paths,
      log: log,
      warn: onWarn,
    );
  }

  Future<void> _copyOrConvertPlistResource(
    String sourcePath,
    String destPath,
  ) async {
    final bytes = await fileSystem.file(sourcePath).readAsBytes();
    fileSystem.file(destPath).parent.createSync(recursive: true);
    try {
      final encoded = runZoned(() {
        final parsed = EntitlementsResolver.parsePlist(bytes);
        return PropertyListSerialization.dataWithPropertyList(parsed);
      }, zoneSpecification: ZoneSpecification(print: (_, _, _, _) {}));
      await fileSystem
          .file(destPath)
          .writeAsBytes(
            encoded.buffer.asUint8List(
              encoded.offsetInBytes,
              encoded.lengthInBytes,
            ),
            flush: true,
          );
    } on Object {
      await AppleMaterializedCopy.copyFile(
        sourcePath,
        destPath,
        fileSystem: fileSystem,
        paths: paths,
        log: log,
        warn: onWarn,
      );
    }
  }

  Future<void> _copyVerbatimEntry(
    String sourcePath, {
    required String bundleDir,
  }) async {
    final type = fileSystem.typeSync(sourcePath);
    if (type == FileSystemEntityType.notFound) {
      throw XcrossError(
        'Resource path declared in xcross_project.yaml does not exist: '
        '$sourcePath',
      );
    }
    final destPath = paths.join(bundleDir, paths.basename(sourcePath));
    if (type == FileSystemEntityType.directory) {
      await AppleMaterializedCopy.copyDirectory(
        sourcePath,
        destPath,
        fileSystem: fileSystem,
        paths: paths,
        log: log,
        warn: onWarn,
      );
    } else {
      await AppleMaterializedCopy.copyFile(
        sourcePath,
        destPath,
        fileSystem: fileSystem,
        paths: paths,
        log: log,
        warn: onWarn,
      );
    }
  }

  String _localizedDestinationDir(String sourcePath, String bundleDir) {
    final parent = paths.basename(paths.dirname(sourcePath));
    if (paths.extension(parent).toLowerCase() == '.lproj') {
      return paths.join(bundleDir, parent);
    }
    return bundleDir;
  }

  String? _selectLaunchStoryboard(
    List<String> storyboards, {
    required String? launchStoryboardName,
  }) {
    if (storyboards.isEmpty) return null;
    if (launchStoryboardName != null &&
        launchStoryboardName.trim().isNotEmpty) {
      final normalizedTarget = _stripStoryboardSuffix(
        launchStoryboardName.trim(),
      ).toLowerCase();
      for (final candidate in storyboards) {
        final stem = paths.basenameWithoutExtension(candidate).toLowerCase();
        if (stem == normalizedTarget) return candidate;
      }
    }
    for (final candidate in storyboards) {
      final stem = paths.basenameWithoutExtension(candidate).toLowerCase();
      if (stem == 'launchscreen' || stem == 'launch screen') {
        return candidate;
      }
    }
    return null;
  }

  String _stripStoryboardSuffix(String name) =>
      name.toLowerCase().endsWith('.storyboard')
      ? name.substring(0, name.length - '.storyboard'.length)
      : name;

  bool _exists(String path) =>
      fileSystem.typeSync(path) != FileSystemEntityType.notFound;
}
