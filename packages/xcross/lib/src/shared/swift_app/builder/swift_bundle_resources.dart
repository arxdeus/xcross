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
import 'package:xcross/src/shared/apple/interface_builder/xib_compiler.dart';
import 'package:xcross/src/shared/apple/localization/xcstrings_compiler.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';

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

  /// Compiles and stages all [resourcePaths] (and optional [verbatimResources]
  /// from `xtool.yml`) into [bundleDir].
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
        log.logWarn('Missing resource path skipped: $normalized');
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
          log.logWarn(
            'Skipping Metal shader ${paths.basename(normalized)}: compiling '
            '.metal shaders requires Apple Xcode Metal compiler tools.',
          );
        case '.xcdatamodeld' || '.xcdatamodel' || '.xcmappingmodel':
          log.logWarn(
            'Skipping Core Data model ${paths.basename(normalized)}: '
            'compiling Core Data models requires Apple momc.',
          );
        case '.mlmodel' || '.mlpackage':
          log.logWarn(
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
      log.logWarn(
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
        log.logWarn(
          'Could not compile launch storyboard '
          '${paths.basename(resolvedLaunchStoryboard)}; falling back to '
          'synthesized UILaunchScreen keys where supported.',
        );
      }
    }

    var copiedCount = 0;

    if (xcstringsFiles.isNotEmpty) {
      final xcstringsCompiler = XcstringsCompiler(
        fileSystem: fileSystem,
        paths: paths,
      );
      for (final file in xcstringsFiles) {
        final result = await xcstringsCompiler.compileFile(
          xcstringsPath: file,
          outputDirectory: bundleDir,
          tableName: paths.basenameWithoutExtension(file),
        );
        for (final warning in result.warnings) {
          log.logWarn(warning);
        }
        copiedCount += result.generatedFiles.length;
      }
    }

    if (xibFiles.isNotEmpty) {
      const xibCompiler = XibCompiler();
      for (final xibPath in xibFiles) {
        final ok = await _compileXibIntoBundle(
          xibPath,
          bundleDir: bundleDir,
          compiler: xibCompiler,
          moduleName: moduleName,
          minimumOsVersion: minimumOsVersion,
        );
        if (ok) copiedCount++;
      }
    }

    for (final resPath in plainResources) {
      await _copyLocalizedOrPlainResource(resPath, bundleDir: bundleDir);
      copiedCount++;
    }

    if (verbatimResources.isNotEmpty) {
      final root = projectRoot ?? paths.current;
      for (final rawEntry in verbatimResources) {
        final segments = SwiftBuildHelpers.splitMixedPath(rawEntry);
        final resolved = paths.isAbsolute(rawEntry)
            ? rawEntry
            : paths.joinAll([root, ...segments]);
        await _copyVerbatimEntry(resolved, bundleDir: bundleDir);
        copiedCount++;
      }
    }

    return SwiftCompiledResources(
      assetCatalogResult: assetResult,
      copiedCount: copiedCount,
    );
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

    void scan(Directory dir) {
      final children = dir.listSync(followLinks: false).toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final entry in children) {
        final ext = paths.extension(entry.path).toLowerCase();
        if (entry is Directory) {
          if (ext == '.xcassets') {
            catalogs.add(entry.path);
          } else {
            scan(entry);
          }
        } else if (entry is File) {
          if (ext == '.xcstrings') {
            xcstringsFiles.add(entry.path);
          } else if (ext == '.xib') {
            xibFiles.add(entry.path);
          }
        }
      }
    }

    scan(rootDir);

    if (catalogs.isNotEmpty) {
      await AppResourceCompiler(
        fileSystem: fileSystem,
        paths: paths,
        log: log,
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
      final xcstringsCompiler = XcstringsCompiler(
        fileSystem: fileSystem,
        paths: paths,
      );
      for (final file in xcstringsFiles) {
        final result = await xcstringsCompiler.compileFile(
          xcstringsPath: file,
          outputDirectory: resourceBundleDir,
          tableName: paths.basenameWithoutExtension(file),
        );
        for (final warning in result.warnings) {
          log.logWarn(warning);
        }
        final source = fileSystem.file(file);
        if (source.existsSync()) source.deleteSync();
      }
    }

    if (xibFiles.isNotEmpty) {
      const xibCompiler = XibCompiler();
      for (final xib in xibFiles) {
        final compiled = await _compileXibIntoBundle(
          xib,
          bundleDir: resourceBundleDir,
          compiler: xibCompiler,
          moduleName: moduleName,
          minimumOsVersion: minimumOsVersion,
        );
        if (compiled) {
          final source = fileSystem.file(xib);
          if (source.existsSync()) source.deleteSync();
        }
      }
    }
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
      log.logWarn(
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
      await SwiftBuildHelpers.copyDirectoryMaterialized(
        sourcePath,
        destPath,
        fileSystem: fileSystem,
        paths: paths,
        log: log,
      );
      return;
    }

    if (paths.extension(name).toLowerCase() == '.plist') {
      await _copyOrConvertPlistResource(sourcePath, destPath);
      return;
    }

    await SwiftBuildHelpers.copyFileMaterialized(
      sourcePath,
      destPath,
      fileSystem: fileSystem,
      paths: paths,
      log: log,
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
        final parsed = SwiftBuildHelpers.parsePlistBytes(bytes);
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
      await SwiftBuildHelpers.copyFileMaterialized(
        sourcePath,
        destPath,
        fileSystem: fileSystem,
        paths: paths,
        log: log,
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
        'Resource path declared in xtool.yml does not exist: $sourcePath',
      );
    }
    final destPath = paths.join(bundleDir, paths.basename(sourcePath));
    if (type == FileSystemEntityType.directory) {
      await SwiftBuildHelpers.copyDirectoryMaterialized(
        sourcePath,
        destPath,
        fileSystem: fileSystem,
        paths: paths,
        log: log,
      );
    } else {
      await SwiftBuildHelpers.copyFileMaterialized(
        sourcePath,
        destPath,
        fileSystem: fileSystem,
        paths: paths,
        log: log,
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
