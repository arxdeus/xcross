// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:apple_developer_kit/shared/appstoreconnect/asc_capabilities.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/entitlements/entitlements_resolver.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/artifact/app_capabilities.dart';
import 'package:xcross/src/shared/artifact/app_entitlements.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_resources.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/product_embedder.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:xcross/src/shared/swiftpm/static_framework_stubs.dart';
import 'package:xcross/src/shared/swiftpm/swift_back_deploy_libraries.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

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

  /// Resolves entitlements using [EntitlementsResolver] and returns extra
  /// `Info.plist` entries (`XCrossEntitlements` and `XCrossCapabilities`) when
  /// [target.embedsEntitlements] is true.
  Map<String, Object?> resolveEntitlementsPlistMetadata({
    required String projectRoot,
    required String appName,
    PbxProject? project,
    PbxObject? pbxTarget,
    String configuration = 'Debug',
    SettingExpander? expand,
    List<String> searchFirst = const [],
  }) {
    if (!target.embedsEntitlements) return const {};
    final fs = target.host.fileSystem;
    final paths = target.host.paths.context;
    final resolved = EntitlementsResolver(fs, paths: paths, warn: log.logWarn)
        .resolve(
          project: project,
          target: pbxTarget,
          configuration: configuration,
          expand: expand,
          root: projectRoot,
          appName: appName,
          searchFirst: searchFirst,
        );
    if (resolved == null || resolved.entitlements.isEmpty) return const {};
    final capabilities = AscCapabilities.forEntitlements(resolved.entitlements);
    return {
      if (capabilities.isNotEmpty) AppCapabilities.infoPlistKey: capabilities,
      AppEntitlements.infoPlistKey: resolved.entitlements,
    };
  }

  /// Copies a dynamic `.framework` directory into `<appPath>/Frameworks/`,
  /// stripping development headers/modules and aligning its Mach-O binary.
  Future<void> copyDynamicFramework(
    String sourceFrameworkDir, {
    required String frameworksDir,
  }) async {
    final fs = target.host.fileSystem;
    final paths = target.host.paths.context;
    final name = paths.basename(sourceFrameworkDir);
    final destination = paths.join(frameworksDir, name);

    await SwiftBuildHelpers.copyDirectoryMaterialized(
      sourceFrameworkDir,
      destination,
      fileSystem: fs,
      paths: paths,
      log: log,
    );

    for (final stripName in const ['Headers', 'PrivateHeaders', 'Modules']) {
      final dir = fs.directory(paths.join(destination, stripName));
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }

    final binaryPath = paths.join(
      destination,
      paths.basenameWithoutExtension(destination),
    );
    if (fs.file(binaryPath).existsSync()) {
      await SwiftBuildHelpers.alignMachOFile(
        binaryPath,
        fileSystem: fs,
        log: log,
      );
      fs.makeExecutable(binaryPath);
    }
  }

  /// Copies a standalone `.dylib` into `<appPath>/Frameworks/` and aligns it.
  Future<void> copyDynamicLibrary(
    String dylibPath, {
    required String frameworksDir,
  }) async {
    final fs = target.host.fileSystem;
    final paths = target.host.paths.context;
    final dest = paths.join(frameworksDir, paths.basename(dylibPath));
    await SwiftBuildHelpers.copyFileMaterialized(
      dylibPath,
      dest,
      fileSystem: fs,
      paths: paths,
      log: log,
    );
    await SwiftBuildHelpers.alignMachOFile(dest, fileSystem: fs, log: log);
    fs.makeExecutable(dest);
  }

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
    moduleName: moduleName,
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
    String? carCacheDirectory,
  }) => _embedSwiftPmArtifacts(
    appPath: appPath,
    libraryPaths: [result.executablePath, ...result.frameworkPaths],
    dynamicProducts: result.dynamicProducts,
    frameworkPaths: result.frameworkPaths,
    resourceBundles: result.resourceBundles,
    moduleName: moduleName,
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
    required String moduleName,
    required String minimumOsVersion,
    required String sdkVersion,
    String? carCacheDirectory,
  }) async {
    final fs = target.host.fileSystem;
    final paths = target.host.paths.context;
    final copier = RecursiveDirectoryCopier(fileSystem: fs, paths: paths);
    final embedder = SwiftPmProductEmbedder(fs, paths, copier: copier);
    final frameworksDir = paths.join(appPath, 'Frameworks');

    if (dynamicProducts.isNotEmpty) {
      fs.directory(frameworksDir).createSync(recursive: true);
      await embedder.copyPluginLibraries(
        dynamicProducts,
        frameworksDir,
        infoPlist: (product) => swiftPmDynamicProductInfoPlist(
          product,
          deploymentTarget: product.minimumOsVersion ?? minimumOsVersion,
          device: target.requiresArm64DeviceCapability,
        ),
      );
    }

    if (frameworkPaths.isNotEmpty) {
      fs.directory(frameworksDir).createSync(recursive: true);
      await embedder.copyMissingFrameworks(frameworkPaths, frameworksDir);
    }

    if (target.embedsEmptyFrameworkStubs && libraryPaths.isNotEmpty) {
      await StaticFrameworkStubs(
        fileSystem: fs,
        paths: paths,
        copier: copier,
      ).embedLinked(
        libraryPaths,
        frameworksDir,
        simulator: target.embedsEmptyFrameworkStubs,
        sdkVersion: sdkVersion,
      );
    }

    if (resourceBundles.isNotEmpty) {
      final copiedBundles = await embedder.copyResourceBundles(
        resourceBundles,
        appPath,
        warn: log.logWarn,
        infoPlist: (bundle, region) => swiftPmResourceBundleInfoPlist(
          bundle,
          deploymentTarget: bundle.minimumOsVersion ?? minimumOsVersion,
          device: target.requiresArm64DeviceCapability,
          paths: paths,
          developmentRegion: region,
        ),
      );
      for (final bundleDir in copiedBundles) {
        await resources.compileNestedResourceBundle(
          bundleDir,
          moduleName: moduleName,
          minimumOsVersion: minimumOsVersion,
          carCacheDirectory: carCacheDirectory,
        );
      }
    }
  }

  /// Embeds Swift back-deploy libraries needed by [executableName] AND any
  /// embedded `.appex` extension binaries, aligns all Mach-O binaries in
  /// [appPath], and runs [target.postAssembleSign].
  Future<void> finalizeAppBundle({
    required String appPath,
    required String executableName,
    required String bundleId,
    required String sdkPath,
  }) async {
    final fs = target.host.fileSystem;
    final paths = target.host.paths.context;
    final sdkRoot = sdkPath.isEmpty
        ? null
        : SwiftBackDeployLibraries.sdkRootOf(paths, sdkPath);
    final backDeploy = SwiftBackDeployLibraries(fs, paths);

    await backDeploy.embed(
      bundleDir: appPath,
      sdkRoot: sdkRoot,
      platform: target.sdkConditionKey,
      executableName: executableName,
      warn: log.logWarn,
    );

    final appFrameworksDir = paths.join(appPath, 'Frameworks');
    final pluginsDir = fs.directory(paths.join(appPath, 'PlugIns'));
    if (pluginsDir.existsSync()) {
      final plugins = pluginsDir.listSync(followLinks: false).toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final entry in plugins) {
        if (entry is! Directory || paths.extension(entry.path) != '.appex') {
          continue;
        }
        final extExec = _bundleExecutableName(entry.path);
        final copiedForExt = await backDeploy.embed(
          bundleDir: entry.path,
          sdkRoot: sdkRoot,
          platform: target.sdkConditionKey,
          executableName: extExec,
          warn: log.logWarn,
        );
        if (copiedForExt.isNotEmpty) {
          fs.directory(appFrameworksDir).createSync(recursive: true);
          for (final dylib in copiedForExt) {
            final targetDylib = paths.join(
              appFrameworksDir,
              paths.basename(dylib),
            );
            if (!fs.file(targetDylib).existsSync()) {
              await SwiftBuildHelpers.copyFileMaterialized(
                dylib,
                targetDylib,
                fileSystem: fs,
                paths: paths,
                log: log,
              );
            }
            final extCopy = fs.file(dylib);
            if (extCopy.existsSync()) extCopy.deleteSync();
          }
          final extFrameworksDir = fs.directory(
            paths.join(entry.path, 'Frameworks'),
          );
          if (extFrameworksDir.existsSync() &&
              extFrameworksDir.listSync().isEmpty) {
            extFrameworksDir.deleteSync();
          }
        }
      }
    }

    await _alignAllMachOsInBundle(appPath, executableName: executableName);
    await target.postAssembleSign(appPath, bundleId: bundleId, log: log);
  }

  Future<void> _alignAllMachOsInBundle(
    String appPath, {
    required String executableName,
  }) async {
    final fs = target.host.fileSystem;
    final paths = target.host.paths.context;

    await SwiftBuildHelpers.alignMachOFile(
      paths.join(appPath, executableName),
      fileSystem: fs,
      log: log,
    );

    await _alignFrameworksDir(paths.join(appPath, 'Frameworks'));

    final pluginsDir = fs.directory(paths.join(appPath, 'PlugIns'));
    if (pluginsDir.existsSync()) {
      final plugins = pluginsDir.listSync(followLinks: false).toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final entry in plugins) {
        if (entry is Directory && paths.extension(entry.path) == '.appex') {
          final extExec = _bundleExecutableName(entry.path);
          await SwiftBuildHelpers.alignMachOFile(
            paths.join(entry.path, extExec),
            fileSystem: fs,
            log: log,
          );
          await _alignFrameworksDir(paths.join(entry.path, 'Frameworks'));
        }
      }
    }
  }

  Future<void> _alignFrameworksDir(String dirPath) async {
    final fs = target.host.fileSystem;
    final paths = target.host.paths.context;
    final dir = fs.directory(dirPath);
    if (!dir.existsSync()) return;

    final entries = dir.listSync(followLinks: false).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final entry in entries) {
      if (entry is Directory && paths.extension(entry.path) == '.framework') {
        final execName = _bundleExecutableName(entry.path);
        await SwiftBuildHelpers.alignMachOFile(
          paths.join(entry.path, execName),
          fileSystem: fs,
          log: log,
        );
      } else if (entry is File && paths.extension(entry.path) == '.dylib') {
        await SwiftBuildHelpers.alignMachOFile(
          entry.path,
          fileSystem: fs,
          log: log,
        );
      }
    }
  }

  String _bundleExecutableName(String bundlePath) {
    final fs = target.host.fileSystem;
    final paths = target.host.paths.context;
    final infoFile = fs.file(paths.join(bundlePath, 'Info.plist'));
    if (infoFile.existsSync()) {
      final bytes = infoFile.readAsBytesSync();
      final decoded = SwiftBuildHelpers.parsePlistBytes(bytes);
      if (decoded is Map) {
        final exec = decoded['CFBundleExecutable'];
        if (exec is String && exec.isNotEmpty) return exec;
      }
    }
    return paths.basenameWithoutExtension(bundlePath);
  }
}
