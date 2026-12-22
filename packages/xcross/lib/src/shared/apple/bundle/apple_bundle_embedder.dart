// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build/apple_native_helpers.dart';
import 'package:xcross/src/shared/apple/bundle/apple_materialized_copy.dart';
import 'package:xcross/src/shared/apple/entitlements/entitlements_resolver.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';
import 'package:xcross/src/shared/swiftpm/product_embedder.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:xcross/src/shared/swiftpm/static_framework_stubs.dart';
import 'package:xcross/src/shared/swiftpm/swift_back_deploy_libraries.dart';

enum AppleExtensionDirectory {
  plugins('PlugIns'),
  extensions('Extensions');

  const AppleExtensionDirectory(this.folder);
  final String folder;

  static AppleExtensionDirectory forProductType(String? type) =>
      type == 'com.apple.product-type.extensionkit-extension'
      ? extensions
      : plugins;
}

Iterable<String> embeddedAppExtensionPaths(
  String appPath,
  HostFileSystemInterface fileSystem,
  p.Context paths,
) sync* {
  for (final location in AppleExtensionDirectory.values) {
    final dir = fileSystem.directory(paths.join(appPath, location.folder));
    if (!dir.existsSync()) continue;
    final entries =
        dir.listSync(followLinks: false).whereType<Directory>().toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    for (final entry in entries) {
      if (paths.extension(entry.path) == '.appex') yield entry.path;
    }
  }
}

/// A prebuilt nested bundle (`.appex` or `.bundle`) to embed into an app.
@internal
@immutable
final class AppleEmbeddedBundle {
  const AppleEmbeddedBundle({
    required this.sourcePath,
    required this.bundleName,
    this.extensionDirectory = AppleExtensionDirectory.plugins,
  });

  final String sourcePath;
  final String bundleName;
  final AppleExtensionDirectory extensionDirectory;
}

/// SwiftPM build outputs and callbacks needed to embed products, frameworks,
/// static stubs, and resource bundles into an Apple `.app`/`.appex` bundle.
@internal
final class AppleSwiftPmEmbedding {
  const AppleSwiftPmEmbedding({
    required this.deploymentTarget,
    required this.sdkName,
    required this.device,
    required this.dynamicProductInfoPlist,
    required this.resourceBundleInfoPlist,
    this.sdkVersion,
    this.libraryPaths = const [],
    this.dynamicProducts = const [],
    this.nativeAssetFrameworks = const [],
    this.frameworkPaths = const [],
    this.resourceBundles = const [],
    this.carCacheDirectory,
    this.onEmbeddedFrameworks,
    this.skipExistingDynamicProducts = false,
    this.linkerSignedStubs = false,
  });

  final List<String> libraryPaths;
  final List<SwiftPmDynamicProduct> dynamicProducts;
  final List<String> nativeAssetFrameworks;
  final List<String> frameworkPaths;
  final List<SwiftPmResourceBundle> resourceBundles;
  final String deploymentTarget;
  final String sdkName;
  final String? sdkVersion;
  final bool device;
  final String Function(SwiftPmDynamicProduct product) dynamicProductInfoPlist;
  final String Function(SwiftPmResourceBundle bundle, String developmentRegion)
  resourceBundleInfoPlist;
  final String? carCacheDirectory;
  final Future<void> Function(List<String> embedded)? onEmbeddedFrameworks;
  final bool skipExistingDynamicProducts;
  final bool linkerSignedStubs;
}

/// Embeds frameworks, dynamic libraries, app extensions, resource bundles, and
/// Swift back-deploy libraries into a staged Apple bundle, and aligns thin
/// Mach-O binaries.
@internal
final class AppleBundleEmbedder {
  const AppleBundleEmbedder({
    required this.fileSystem,
    required this.paths,
    required this.copier,
    required this.log,
    this.warn,
  });

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final RecursiveDirectoryCopier copier;
  final Log log;
  final void Function(String message)? warn;

  void _warn(String message) {
    if (warn case final callback?) {
      callback(message);
    } else {
      log.logWarn(message);
    }
  }

  /// Copies a dynamic `.framework` directory into [frameworksDir], stripping
  /// development headers/modules by default and aligning its Mach-O binary.
  Future<void> copyDynamicFramework(
    String sourceFrameworkDir, {
    required String frameworksDir,
    bool stripHeaders = true,
    bool alignMachO = true,
  }) async {
    final name = paths.basename(sourceFrameworkDir);
    final destination = paths.join(frameworksDir, name);
    await AppleMaterializedCopy.copyDirectory(
      sourceFrameworkDir,
      destination,
      fileSystem: fileSystem,
      paths: paths,
      log: log,
      warn: warn,
    );
    if (stripHeaders) {
      for (final stripName in const ['Headers', 'PrivateHeaders', 'Modules']) {
        final dir = fileSystem.directory(paths.join(destination, stripName));
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      }
    }
    final binaryPath = paths.join(
      destination,
      paths.basenameWithoutExtension(destination),
    );
    if (fileSystem.file(binaryPath).existsSync()) {
      if (alignMachO) {
        await AppleNativeHelpers.alignMachOFile(
          binaryPath,
          fileSystem: fileSystem,
          log: log,
        );
      }
      fileSystem.makeExecutable(binaryPath);
    }
  }

  /// Copies a standalone `.dylib` into [frameworksDir] and aligns it.
  Future<void> copyDynamicLibrary(
    String dylibPath, {
    required String frameworksDir,
    bool alignMachO = true,
  }) async {
    final dest = paths.join(frameworksDir, paths.basename(dylibPath));
    await AppleMaterializedCopy.copyFile(
      dylibPath,
      dest,
      fileSystem: fileSystem,
      paths: paths,
      log: log,
      warn: warn,
    );
    if (alignMachO) {
      await AppleNativeHelpers.alignMachOFile(
        dest,
        fileSystem: fileSystem,
        log: log,
      );
    }
    fileSystem.makeExecutable(dest);
  }

  /// Copies each `.appex` extension bundle into its designated directory.
  Future<void> embedAppExtensions(
    List<AppleEmbeddedBundle> extensions, {
    required String appPath,
  }) async {
    for (final extension in extensions) {
      final destination = paths.join(
        appPath,
        extension.extensionDirectory.folder,
      );
      await fileSystem.directory(destination).create(recursive: true);
      await copier.copy(
        extension.sourcePath,
        paths.join(destination, extension.bundleName),
      );
    }
  }

  /// Copies each standalone `.bundle` into `<appPath>/`.
  Future<void> embedResourceBundles(
    List<AppleEmbeddedBundle> bundles, {
    required String appPath,
  }) async {
    for (final bundle in bundles) {
      await AppleMaterializedCopy.copyDirectory(
        bundle.sourcePath,
        paths.join(appPath, bundle.bundleName),
        fileSystem: fileSystem,
        paths: paths,
        log: log,
        warn: warn,
      );
    }
  }

  /// Embeds SwiftPM dynamic products, native assets, prebuilt frameworks,
  /// static stubs, and compiled resource bundles.
  Future<void> embedSwiftPm(
    AppleSwiftPmEmbedding embedding, {
    required String appPath,
    String? frameworksAppPath,
  }) async {
    final embedder = SwiftPmProductEmbedder(fileSystem, paths, copier: copier);
    final frameworksDir = paths.join(
      frameworksAppPath ?? appPath,
      'Frameworks',
    );
    final productsToEmbed = embedding.skipExistingDynamicProducts
        ? [
            for (final product in embedding.dynamicProducts)
              if (!fileSystem
                  .directory(paths.join(frameworksDir, product.frameworkName))
                  .existsSync())
                product,
          ]
        : embedding.dynamicProducts;

    final hasFrameworksToWrite =
        productsToEmbed.isNotEmpty ||
        embedding.nativeAssetFrameworks.isNotEmpty ||
        embedding.frameworkPaths.isNotEmpty;
    if (hasFrameworksToWrite) {
      await fileSystem.directory(frameworksDir).create(recursive: true);
    }

    if (productsToEmbed.isNotEmpty) {
      await embedder.copyPluginLibraries(
        productsToEmbed,
        frameworksDir,
        infoPlist: embedding.dynamicProductInfoPlist,
      );
    }
    if (embedding.nativeAssetFrameworks.isNotEmpty) {
      await embedder.copyNativeAssetFrameworks(
        embedding.nativeAssetFrameworks,
        frameworksDir,
      );
    }
    if (embedding.frameworkPaths.isNotEmpty) {
      final embedded = await embedder.copyMissingFrameworks(
        embedding.frameworkPaths,
        frameworksDir,
      );
      if (embedding.onEmbeddedFrameworks case final onEmbedded?) {
        await onEmbedded(embedded);
      }
    }
    if (embedding.libraryPaths.isNotEmpty) {
      await StaticFrameworkStubs(
        fileSystem: fileSystem,
        paths: paths,
        copier: copier,
        linkerSignedStubs: embedding.linkerSignedStubs,
      ).embedLinked(
        embedding.libraryPaths,
        frameworksDir,
        simulator: !embedding.device,
        sdkVersion: embedding.sdkVersion,
      );
    }
    if (embedding.resourceBundles.isNotEmpty) {
      await embedder.copyResourceBundles(
        embedding.resourceBundles,
        appPath,
        warn: _warn,
        infoPlist: embedding.resourceBundleInfoPlist,
        carCacheDirectory: embedding.carCacheDirectory,
        log: log,
      );
    }
  }

  /// Embeds Swift back-deployment libraries needed by the main executable and
  /// any embedded `.appex` binaries into `<appPath>/Frameworks/`.
  Future<void> embedSwiftBackDeployLibraries({
    required String appPath,
    required String executableName,
    required String sdkName,
    required String? sdkPath,
    void Function(String message)? warn,
  }) async {
    final backDeploy = SwiftBackDeployLibraries(fileSystem, paths);
    final sdkRoot = sdkPath == null || sdkPath.isEmpty
        ? null
        : SwiftBackDeployLibraries.sdkRootOf(paths, sdkPath);
    final platform = SwiftBackDeployLibraries.platformOf(sdkName);
    final warnCallback = warn ?? _warn;

    await backDeploy.embed(
      bundleDir: appPath,
      sdkRoot: sdkRoot,
      platform: platform,
      executableName: executableName,
      warn: warnCallback,
    );

    final appFrameworksDir = paths.join(appPath, 'Frameworks');
    for (final appexPath in embeddedAppExtensionPaths(
      appPath,
      fileSystem,
      paths,
    )) {
      final extExec = _bundleExecutableName(appexPath);
      final copiedForExt = await backDeploy.embed(
        bundleDir: appexPath,
        sdkRoot: sdkRoot,
        platform: platform,
        executableName: extExec,
        warn: warnCallback,
      );
      if (copiedForExt.isEmpty) continue;
      fileSystem.directory(appFrameworksDir).createSync(recursive: true);
      for (final dylib in copiedForExt) {
        final targetDylib = paths.join(appFrameworksDir, paths.basename(dylib));
        if (!fileSystem.file(targetDylib).existsSync()) {
          await AppleMaterializedCopy.copyFile(
            dylib,
            targetDylib,
            fileSystem: fileSystem,
            paths: paths,
            log: log,
            warn: warnCallback,
          );
        }
        final extCopy = fileSystem.file(dylib);
        if (extCopy.existsSync()) extCopy.deleteSync();
      }
      final extFrameworksDir = fileSystem.directory(
        paths.join(appexPath, 'Frameworks'),
      );
      if (extFrameworksDir.existsSync() &&
          extFrameworksDir.listSync().isEmpty) {
        extFrameworksDir.deleteSync();
      }
    }
  }

  /// Aligns thin 64-bit Mach-O string tables for the main executable, all
  /// embedded `Frameworks/`, and all `.appex` binaries inside [appPath].
  Future<void> alignAllMachOs(
    String appPath, {
    required String executableName,
  }) async {
    await AppleNativeHelpers.alignMachOFile(
      paths.join(appPath, executableName),
      fileSystem: fileSystem,
      log: log,
    );
    await _alignFrameworksDir(paths.join(appPath, 'Frameworks'));

    for (final appexPath in embeddedAppExtensionPaths(
      appPath,
      fileSystem,
      paths,
    )) {
      final extExec = _bundleExecutableName(appexPath);
      await AppleNativeHelpers.alignMachOFile(
        paths.join(appexPath, extExec),
        fileSystem: fileSystem,
        log: log,
      );
      await _alignFrameworksDir(paths.join(appexPath, 'Frameworks'));
    }
  }

  Future<void> _alignFrameworksDir(String dirPath) async {
    final dir = fileSystem.directory(dirPath);
    if (!dir.existsSync()) return;
    final entries = dir.listSync(followLinks: false).toList()
      ..sort(
        (a, b) => paths.basename(a.path).compareTo(paths.basename(b.path)),
      );
    for (final entry in entries) {
      final name = paths.basename(entry.path);
      final entryPath = paths.join(dirPath, name);
      if (entry is Directory && paths.extension(name) == '.framework') {
        final execName = _bundleExecutableName(entryPath);
        await AppleNativeHelpers.alignMachOFile(
          paths.join(entryPath, execName),
          fileSystem: fileSystem,
          log: log,
        );
      } else if (entry is File && paths.extension(name) == '.dylib') {
        await AppleNativeHelpers.alignMachOFile(
          entryPath,
          fileSystem: fileSystem,
          log: log,
        );
      }
    }
  }

  String _bundleExecutableName(String bundlePath) {
    final infoFile = fileSystem.file(paths.join(bundlePath, 'Info.plist'));
    if (infoFile.existsSync()) {
      try {
        final decoded = EntitlementsResolver.parsePlist(
          infoFile.readAsBytesSync(),
        );
        if (decoded is Map) {
          final exec = decoded['CFBundleExecutable'];
          if (exec is String && exec.isNotEmpty) return exec;
        }
      } on Object {
        // Fall back to bundle basename below when Info.plist is unreadable.
      }
    }
    return paths.basenameWithoutExtension(bundlePath);
  }
}
