// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/swift_app/builder/native_target_compiler.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_assembler.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_resources.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_info_plist.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_toolchain.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project.dart';
import 'package:xcross/src/shared/swift_app/project/swiftpm_manifest_info.dart';
import 'package:xcross/src/shared/swift_app/project/xtool_config.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/package_builder.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_workspace.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

/// Builds SwiftPM and `xtool.yml` iOS apps (both `.library` apps wrapped
/// without mutating the user's package directory and direct `.executable`
/// apps) in debug and release configurations.
@internal
final class SwiftPmAppBuilder<T extends PlatformHostInterface> {
  const SwiftPmAppBuilder({
    required this.runner,
    required this.target,
    required this.toolchain,
    required this.swiftPmBuilder,
    required this.compiler,
    required this.resources,
    required this.infoPlist,
    required this.assembler,
  });

  final ProcessRunner<T> runner;
  final SwiftAppTarget<T> target;
  final SwiftToolchain<T> toolchain;
  final SwiftPmPackageBuilder<T> swiftPmBuilder;
  final NativeTargetCompiler<T> compiler;
  final SwiftBundleResources resources;
  final SwiftInfoPlist<T> infoPlist;
  final SwiftBundleAssembler<T> assembler;

  /// Builds [project] according to [options] and returns the packaged `.app`
  /// [PackResult].
  Future<PackResult> build(
    SwiftProject project, {
    required SwiftBuildOptions options,
  }) async {
    final fs = runner.host.fileSystem;
    final paths = runner.host.paths.context;

    final manifest =
        project.manifestInfo ??
        await SwiftPmManifestInspector(
          runner: runner,
          hostPolicy: swiftPmBuilder.engine.hostPolicy,
        ).inspectWithFallback(project.root, warn: runner.log.logWarn);

    final selectedProduct = _selectProduct(
      manifest,
      requestedName:
          options.product ?? project.xtoolConfig?.product ?? project.product,
    );

    final minimumOsVersion =
        project.iosDeploymentTarget ?? manifest.iosDeploymentTarget ?? '16.0';
    final productName = selectedProduct.name;
    final appName = options.appName ?? project.appName ?? productName;
    final executableName = appName;
    final bundleId =
        options.bundleId ??
        project.xtoolConfig?.tryResolveBundleId(productName) ??
        project.bundleId ??
        _fallbackBundleId(productName);

    final outputDir = target.outputDirectory(project.root);
    final intermediatesDir = target.intermediatesDirectory(project.root);
    final carCacheDir = paths.join(intermediatesDir, 'car-cache');
    fs.directory(outputDir).createSync(recursive: true);
    fs.directory(intermediatesDir).createSync(recursive: true);
    fs.directory(carCacheDir).createSync(recursive: true);

    final workspace = swiftPmBuilder.workspaceFor(
      project.root,
      environment: runner.effectiveEnvironment,
    );
    final swiftPmConfig = options.configuration == SwiftConfiguration.release
        ? SwiftPmBuildConfiguration.release
        : SwiftPmBuildConfiguration.debug;

    final SwiftPmExecutableResult execResult;
    if (selectedProduct.kind == SwiftPmProductKind.library) {
      execResult = await _buildLibraryWrapper(
        project: project,
        productName: productName,
        workspace: workspace,
        minimumOsVersion: minimumOsVersion,
        configuration: swiftPmConfig,
      );
    } else {
      execResult = await swiftPmBuilder.buildExecutable(
        workspace: workspace,
        packageDir: project.root,
        productName: productName,
        deploymentTarget: IosDeploymentTarget(
          minimumOsVersion,
          platform: target.buildPlatform,
        ),
        executableName: productName,
        configuration: swiftPmConfig,
        allowModuleWarmup: false,
      );
    }

    final appPath = paths.join(outputDir, '$appName.app');
    if (fs.directory(appPath).existsSync()) {
      fs.directory(appPath).deleteSync(recursive: true);
    }
    fs.directory(appPath).createSync(recursive: true);

    final destExecutable = paths.join(appPath, executableName);
    await SwiftBuildHelpers.copyFileMaterialized(
      execResult.executablePath,
      destExecutable,
      fileSystem: fs,
      paths: paths,
      log: runner.log,
    );
    runner.makeExecutable(destExecutable);

    await assembler.embedSwiftPmExecutableResult(
      execResult,
      appPath: appPath,
      moduleName: SwiftBuildHelpers.sanitizeModuleName(productName),
      minimumOsVersion: minimumOsVersion,
      sdkVersion: toolchain.sdkVersion,
      carCacheDirectory: carCacheDir,
    );

    final extensions = project.xtoolConfig?.extensions ?? const [];
    if (extensions.isNotEmpty) {
      await _buildExtensions(
        extensions,
        project: project,
        manifest: manifest,
        appPath: appPath,
        appBundleId: bundleId,
        minimumOsVersion: minimumOsVersion,
        configuration: options.configuration,
        intermediatesDir: intermediatesDir,
        carCacheDir: carCacheDir,
        execResult: execResult,
      );
    }

    final xtoolConfig = project.xtoolConfig;
    final verbatimResources = xtoolConfig?.resources ?? const <String>[];
    final sourcePlistPath = xtoolConfig?.infoPath == null
        ? null
        : paths.joinAll([
            project.root,
            ...SwiftBuildHelpers.splitMixedPath(xtoolConfig!.infoPath!),
          ]);
    final sourcePlist = infoPlist.readPlistIfExists(sourcePlistPath);

    final launchStoryboardName =
        sourcePlist?['UILaunchStoryboardName'] as String?;
    final compiledResources = verbatimResources.isEmpty
        ? null
        : await resources.compileAndStage(
            resourcePaths: const [],
            bundleDir: appPath,
            moduleName: SwiftBuildHelpers.sanitizeModuleName(productName),
            minimumOsVersion: minimumOsVersion,
            launchStoryboardName: launchStoryboardName,
            carCacheDirectory: carCacheDir,
            projectRoot: project.root,
            verbatimResources: verbatimResources,
          );

    final entitlementsSearch = <String>[
      if (xtoolConfig?.entitlementsPath case final ent?)
        paths.joinAll([project.root, ...SwiftBuildHelpers.splitMixedPath(ent)]),
    ];
    final entitlementKeys = assembler.resolveEntitlementsPlistMetadata(
      projectRoot: project.root,
      appName: appName,
      searchFirst: entitlementsSearch,
    );

    final buildSettings = <String, String>{
      'PRODUCT_NAME': productName,
      'PRODUCT_MODULE_NAME': SwiftBuildHelpers.sanitizeModuleName(productName),
      'PRODUCT_BUNDLE_IDENTIFIER': bundleId,
      'EXECUTABLE_NAME': executableName,
      'IPHONEOS_DEPLOYMENT_TARGET': minimumOsVersion,
      'MARKETING_VERSION': '1.0',
      'CURRENT_PROJECT_VERSION': '1',
      'DEVELOPMENT_LANGUAGE': 'en',
      'TARGET_NAME': productName,
      'SRCROOT': project.root,
      'PROJECT_DIR': project.root,
    };

    final iconPath = xtoolConfig?.iconPath == null
        ? null
        : paths.joinAll([
            project.root,
            ...SwiftBuildHelpers.splitMixedPath(xtoolConfig!.iconPath!),
          ]);

    final hasCustomLaunch =
        sourcePlist?.containsKey('UILaunchScreen') == true ||
        sourcePlist?.containsKey('UILaunchStoryboardName') == true ||
        (compiledResources?.assetCatalogResult?.storyboardCompiled ?? false);

    await infoPlist.writeAppInfoPlist(
      bundleDir: appPath,
      bundleId: bundleId,
      executableName: executableName,
      productName: productName,
      minimumOsVersion: minimumOsVersion,
      sdkPath: toolchain.sdkPath,
      buildSettings: buildSettings,
      sourcePlist: {...?sourcePlist, ...entitlementKeys},
      compiledResources: compiledResources?.assetCatalogResult,
      iconPath: iconPath,
      includeDefaultLaunchScreen: !hasCustomLaunch,
    );

    await assembler.finalizeAppBundle(
      appPath: appPath,
      executableName: executableName,
      bundleId: bundleId,
      sdkPath: toolchain.sdkPath,
    );

    return PackResult(
      outputPath: appPath,
      bundleId: bundleId,
      projectRoot: project.root,
    );
  }

  SwiftPmProductInfo _selectProduct(
    SwiftPmManifestInfo manifest, {
    required String? requestedName,
  }) {
    final products = manifest.products;
    if (products.isEmpty) {
      throw XcrossError(
        'No library or executable products declared in Package.swift '
        'for "${manifest.name}".',
      );
    }
    if (requestedName != null && requestedName.trim().isNotEmpty) {
      final needle = requestedName.trim();
      for (final product in products) {
        if (product.name == needle) return product;
      }
      final available = [for (final p in products) p.name]..sort();
      throw XcrossError(
        'SwiftPM product "$needle" not found. Available products: '
        '${available.join(', ')}',
      );
    }
    for (final product in products) {
      if (product.name == manifest.name) return product;
    }
    return products.firstWhere(
      (p) => p.kind == SwiftPmProductKind.executable,
      orElse: () => products.first,
    );
  }

  Future<SwiftPmExecutableResult> _buildLibraryWrapper({
    required SwiftProject project,
    required String productName,
    required SwiftPmWorkspace workspace,
    required String minimumOsVersion,
    required SwiftPmBuildConfiguration configuration,
  }) async {
    final fs = runner.host.fileSystem;
    final paths = runner.host.paths.context;
    final sanitized = SwiftBuildHelpers.sanitizeModuleName(productName);
    final wrapperTarget = '${sanitized}AppWrapper';
    final wrapperDir = paths.join(workspace.packages, '$sanitized-app');
    final wrapperSourcesDir = paths.join(wrapperDir, 'Sources', wrapperTarget);
    fs.directory(wrapperSourcesDir).createSync(recursive: true);

    final packagePath = paths.normalize(project.root);
    final packageIdentity = paths.basename(packagePath).toLowerCase();

    final manifestText =
        '''
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "${_escapeSwift(wrapperTarget)}",
    platforms: [.iOS("${_escapeSwift(minimumOsVersion)}")],
    products: [
        .executable(
            name: "${_escapeSwift(wrapperTarget)}",
            targets: ["${_escapeSwift(wrapperTarget)}"]
        ),
    ],
    dependencies: [
        .package(path: "${_escapeSwift(packagePath)}"),
    ],
    targets: [
        .executableTarget(
            name: "${_escapeSwift(wrapperTarget)}",
            dependencies: [
                .product(name: "${_escapeSwift(productName)}", package: "${_escapeSwift(packageIdentity)}"),
            ],
            path: "Sources/$wrapperTarget"
        ),
    ]
)
''';

    await fs
        .file(paths.join(wrapperDir, 'Package.swift'))
        .writeAsString(manifestText, flush: true);
    await fs
        .file(paths.join(wrapperSourcesDir, 'stub.c'))
        .writeAsString(
          '// Entry-point wrapper stub for library-based iOS app.\n',
          flush: true,
        );

    final execResult = await swiftPmBuilder.buildExecutable(
      workspace: workspace,
      packageDir: wrapperDir,
      productName: wrapperTarget,
      deploymentTarget: IosDeploymentTarget(
        minimumOsVersion,
        platform: target.buildPlatform,
      ),
      executableName: wrapperTarget,
      configuration: configuration,
    );
    return execResult;
  }

  Future<void> _buildExtensions(
    List<XtoolExtensionConfig> extensions, {
    required SwiftProject project,
    required SwiftPmManifestInfo manifest,
    required String appPath,
    required String appBundleId,
    required String minimumOsVersion,
    required SwiftConfiguration configuration,
    required String intermediatesDir,
    required String carCacheDir,
    required SwiftPmExecutableResult execResult,
  }) async {
    final fs = runner.host.fileSystem;
    final paths = runner.host.paths.context;
    final pluginsDir = paths.join(appPath, 'PlugIns');
    fs.directory(pluginsDir).createSync(recursive: true);

    final macroArgs = (await swiftPmBuilder.macroServer(
      projectRoot: project.root,
      swiftc: toolchain.swiftc,
      sdkPath: toolchain.sdkPath,
      environment: runner.effectiveEnvironment,
    )).swiftcArguments;

    for (final ext in extensions) {
      final targetInfo = _findExtensionTarget(manifest, ext.product);
      final sourceRoot = _resolveExtensionSourceDir(
        project.root,
        targetName: targetInfo?.name ?? ext.product,
        declaredPath: targetInfo?.path,
        paths: paths,
      );
      final sources = _collectExtensionSources(
        sourceRoot,
        fs: fs,
        paths: paths,
      );
      final extBundleDir = paths.join(pluginsDir, '${ext.product}.appex');
      fs.directory(extBundleDir).createSync(recursive: true);
      final extBinaryPath = paths.join(extBundleDir, ext.product);

      await compiler.compileAndLink(
        NativeTargetRequest(
          targetName: ext.product,
          productName: ext.product,
          moduleName: SwiftBuildHelpers.sanitizeModuleName(ext.product),
          productKind: NativeTargetProductKind.appExtension,
          minimumOsVersion: minimumOsVersion,
          configuration: configuration,
          intermediatesDir: paths.join(
            intermediatesDir,
            'extensions',
            SwiftBuildHelpers.sanitizeModuleName(ext.product),
          ),
          outputBinaryPath: extBinaryPath,
          swiftFiles: sources.swiftFiles,
          objcFiles: sources.objcFiles,
          objcxxFiles: sources.objcxxFiles,
          cFiles: sources.cFiles,
          cxxFiles: sources.cxxFiles,
          swiftIncludePaths: [
            if (execResult.modulesPath case final mods? when mods.isNotEmpty)
              mods,
          ],
          frameworkSearchPaths: [
            for (final fw in execResult.frameworkPaths) paths.dirname(fw),
          ],
          linkedLibraries: execResult.dylibPaths,
          macroServerArguments: macroArgs,
          workingDirectory: project.root,
        ),
      );

      final manifestResourcePaths = <String>[
        for (final res
            in targetInfo?.resources ?? const <SwiftPmResourceInfo>[])
          paths.joinAll([
            sourceRoot,
            ...SwiftBuildHelpers.splitMixedPath(res.path),
          ]),
      ];

      if (manifestResourcePaths.isNotEmpty || ext.resources.isNotEmpty) {
        await resources.compileAndStage(
          resourcePaths: manifestResourcePaths,
          bundleDir: extBundleDir,
          moduleName: SwiftBuildHelpers.sanitizeModuleName(ext.product),
          minimumOsVersion: minimumOsVersion,
          carCacheDirectory: carCacheDir,
          projectRoot: project.root,
          verbatimResources: ext.resources,
        );
      }

      final extInfoPath = paths.joinAll([
        project.root,
        ...SwiftBuildHelpers.splitMixedPath(ext.infoPath),
      ]);
      final extSourcePlist = infoPlist.readPlistIfExists(extInfoPath);
      final extBundleId = ext.resolveBundleId(appBundleId);
      final extSettings = <String, String>{
        'PRODUCT_NAME': ext.product,
        'PRODUCT_MODULE_NAME': SwiftBuildHelpers.sanitizeModuleName(
          ext.product,
        ),
        'PRODUCT_BUNDLE_IDENTIFIER': extBundleId,
        'EXECUTABLE_NAME': ext.product,
        'IPHONEOS_DEPLOYMENT_TARGET': minimumOsVersion,
      };
      await infoPlist.writeAuxiliaryBundlePlist(
        bundleDir: extBundleDir,
        packageType: 'XPC!',
        bundleId: extBundleId,
        executableName: ext.product,
        productName: ext.product,
        minimumOsVersion: minimumOsVersion,
        sdkPath: toolchain.sdkPath,
        buildSettings: extSettings,
        sourcePlist: extSourcePlist,
      );
    }
  }

  SwiftPmTargetInfo? _findExtensionTarget(
    SwiftPmManifestInfo manifest,
    String productOrTarget,
  ) {
    for (final product in manifest.products) {
      if (product.name == productOrTarget && product.targets.isNotEmpty) {
        final targetName = product.targets.first;
        for (final t in manifest.targets) {
          if (t.name == targetName) return t;
        }
      }
    }
    for (final t in manifest.targets) {
      if (t.name == productOrTarget) return t;
    }
    return null;
  }

  String _resolveExtensionSourceDir(
    String projectRoot, {
    required String targetName,
    required String? declaredPath,
    required p.Context paths,
  }) {
    if (declaredPath != null && declaredPath.isNotEmpty) {
      return paths.joinAll([
        projectRoot,
        ...SwiftBuildHelpers.splitMixedPath(declaredPath),
      ]);
    }
    return paths.join(projectRoot, 'Sources', targetName);
  }

  ({
    List<String> swiftFiles,
    List<String> objcFiles,
    List<String> objcxxFiles,
    List<String> cFiles,
    List<String> cxxFiles,
  })
  _collectExtensionSources(
    String sourceRoot, {
    required HostFileSystemInterface fs,
    required p.Context paths,
  }) {
    final dir = fs.directory(sourceRoot);
    if (!dir.existsSync()) {
      throw XcrossError(
        'Extension source directory does not exist: $sourceRoot',
      );
    }
    final swiftFiles = <String>[];
    final objcFiles = <String>[];
    final objcxxFiles = <String>[];
    final cFiles = <String>[];
    final cxxFiles = <String>[];

    final entries = dir.listSync(recursive: true, followLinks: false).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final entry in entries) {
      if (entry is! File) continue;
      switch (paths.extension(entry.path).toLowerCase()) {
        case '.swift':
          swiftFiles.add(entry.path);
        case '.m':
          objcFiles.add(entry.path);
        case '.mm':
          objcxxFiles.add(entry.path);
        case '.c':
          cFiles.add(entry.path);
        case '.cpp' || '.cc' || '.cxx':
          cxxFiles.add(entry.path);
      }
    }
    return (
      swiftFiles: swiftFiles,
      objcFiles: objcFiles,
      objcxxFiles: objcxxFiles,
      cFiles: cFiles,
      cxxFiles: cxxFiles,
    );
  }

  String _escapeSwift(String value) =>
      value.replaceAll(r'\', r'\\').replaceAll('"', r'\"');

  String _fallbackBundleId(String productName) {
    final sanitized = productName
        .toLowerCase()
        .replaceAll(RegExp('[^a-z0-9]+'), '')
        .trim();
    return 'com.example.${sanitized.isEmpty ? 'app' : sanitized}';
  }
}
