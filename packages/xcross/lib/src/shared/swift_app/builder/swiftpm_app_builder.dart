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
import 'package:xcross/src/shared/apple/app_resource_compiler.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/apple/bundle/apple_app_bundle_assembler.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_assembler.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_resources.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_info_plist.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_pods.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_toolchain.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_config.dart';
import 'package:xcross/src/shared/swift_app/project/swiftpm_manifest_info.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/package_builder.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_workspace.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

/// Builds SwiftPM and `xcross_project.yaml` (`swift:`) iOS apps (both
/// `.library` apps wrapped without mutating the user's package directory and
/// direct `.executable` apps) in debug and release configurations.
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
    final packageRoot = _resolvePackageRoot(project, paths: paths);

    final manifest =
        project.manifestInfo ??
        await SwiftPmManifestInspector(
          runner: runner,
          hostPolicy: swiftPmBuilder.engine.hostPolicy,
        ).inspectWithFallback(packageRoot, warn: runner.log.logWarn);

    final selectedProduct = _selectProduct(
      manifest,
      requestedName:
          options.product ?? project.projectConfig?.product ?? project.product,
    );

    final minimumOsVersion =
        project.iosDeploymentTarget ?? manifest.iosDeploymentTarget ?? '16.0';
    final productName = selectedProduct.name;
    final appName = options.appName ?? project.appName ?? productName;
    final executableName = appName;
    final bundleId =
        options.bundleId ??
        project.projectConfig?.tryResolveBundleId(productName) ??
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

    final pods = await SwiftPods.build(
      platform: target,
      runner: runner,
      compiler: compiler,
      swiftPmBuilder: swiftPmBuilder,
      directory: packageRoot,
      appTarget: productName,
      configuration: options.configuration.xcodeName,
      minimumOs: minimumOsVersion,
      intermediatesDir: intermediatesDir,
    );
    final SwiftPmExecutableResult execResult;
    if (selectedProduct.kind == SwiftPmProductKind.library) {
      execResult = await _buildLibraryWrapper(
        pods: pods,
        packageRoot: packageRoot,
        productName: productName,
        workspace: workspace,
        minimumOsVersion: minimumOsVersion,
        configuration: swiftPmConfig,
      );
    } else {
      execResult = await swiftPmBuilder.buildExecutable(
        workspace: workspace,
        packageDir: packageRoot,
        productName: productName,
        deploymentTarget: IosDeploymentTarget(
          minimumOsVersion,
          platform: target.buildPlatform,
        ),
        executableName: productName,
        configuration: swiftPmConfig,
        allowModuleWarmup: false,
        frameworkSearchPaths: pods?.products.frameworkPaths ?? const [],
        extraLinkerArguments: pods?.linkerArguments ?? const [],
        extraSwiftBuildArguments: pods?.swiftBuildArguments ?? const [],
      );
    }

    final appPath = paths.join(outputDir, '$appName.app');
    final projectConfig = project.projectConfig;
    final verbatimResources = projectConfig?.resources ?? const <String>[];
    final sourcePlistPath = projectConfig?.infoPath == null
        ? null
        : paths.joinAll([
            project.root,
            ...SwiftBuildHelpers.splitMixedPath(projectConfig!.infoPath!),
          ]);
    final sourcePlist = infoPlist.readPlistIfExists(sourcePlistPath);
    final sanitizedModule = SwiftBuildHelpers.sanitizeModuleName(productName);
    final bundleEntitlements = <String, Map<String, Object?>>{};

    final appAssembler = AppleAppBundleAssembler(
      fileSystem: fs,
      paths: paths,
      copier: RecursiveDirectoryCopier(fileSystem: fs, paths: paths),
      log: runner.log,
    );
    await appAssembler.assemble(
      AppleBundleSpec(
        destinationAppPath: appPath,
        executableSourcePath: execResult.executablePath,
        executableName: executableName,
        sdkName: target.buildPlatform.sdkName,
        sdkPath: toolchain.sdkPath,
        makeExecutable: runner.makeExecutable,
        onWarning: runner.log.logWarn,
        dynamicFrameworks: pods?.products.dynamicFrameworks ?? const [],
        dynamicLibraries: pods?.products.dynamicLibraries ?? const [],
        embedsEntitlements: target.embedsEntitlements,
        stageCustomContents: (stagingPath) async {
          await assembler.embedSwiftPmExecutableResult(
            execResult,
            appPath: stagingPath,
            moduleName: sanitizedModule,
            minimumOsVersion: minimumOsVersion,
            sdkVersion: toolchain.sdkVersion,
            carCacheDirectory: carCacheDir,
          );
          if (pods != null && pods.bundles.isNotEmpty) {
            await assembler.embedPodBundles(
              pods.bundles,
              appPath: stagingPath,
              minimumOsVersion: minimumOsVersion,
              sdkVersion: toolchain.sdkVersion,
              carCacheDirectory: carCacheDir,
            );
          }
          final extensions = project.projectConfig?.extensions ?? const [];
          if (extensions.isNotEmpty) {
            await _buildExtensions(
              extensions,
              project: project,
              packageRoot: packageRoot,
              manifest: manifest,
              workspace: workspace,
              appPath: stagingPath,
              appBundleId: bundleId,
              minimumOsVersion: minimumOsVersion,
              swiftPmConfig: swiftPmConfig,
              carCacheDir: carCacheDir,
              bundleEntitlements: bundleEntitlements,
            );
          }
        },
        stageResourcesAndInfoPlist: (stagingPath) async {
          final buildSettings = <String, String>{
            'PRODUCT_NAME': productName,
            'PRODUCT_MODULE_NAME': sanitizedModule,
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

          final explicitAppEntitlementsPath =
              projectConfig?.entitlementsPath == null
              ? null
              : paths.joinAll([
                  project.root,
                  ...SwiftBuildHelpers.splitMixedPath(
                    projectConfig!.entitlementsPath!,
                  ),
                ]);
          final resolvedEntitlements = assembler.resolveEntitlements(
            projectRoot: project.root,
            appName: appName,
            explicitEntitlementsPath: explicitAppEntitlementsPath,
            searchFirst: [packageRoot, project.root],
            variables: buildSettings,
            subject: appName,
          );
          if (resolvedEntitlements.appGroups.isNotEmpty) {
            buildSettings.putIfAbsent(
              'CUSTOM_GROUP_ID',
              () => resolvedEntitlements.appGroups.first,
            );
          }
          if (resolvedEntitlements.entitlements.isNotEmpty) {
            bundleEntitlements[''] = resolvedEntitlements.entitlements;
          }

          final rawLaunchStoryboard = sourcePlist == null
              ? null
              : AppResourceCompiler.launchStoryboardNameOfDict(sourcePlist);
          final launchStoryboardName = rawLaunchStoryboard == null
              ? null
              : expandBuildSettings(rawLaunchStoryboard, buildSettings);
          final compiledResources =
              verbatimResources.isEmpty &&
                  (pods == null || pods.resources.isEmpty)
              ? null
              : await resources.compileAndStage(
                  resourcePaths: [
                    if (pods != null)
                      for (final resource in pods.resources) resource.source,
                  ],
                  bundleDir: stagingPath,
                  moduleName: sanitizedModule,
                  minimumOsVersion: minimumOsVersion,
                  launchStoryboardName: launchStoryboardName,
                  carCacheDirectory: carCacheDir,
                  projectRoot: project.root,
                  verbatimResources: verbatimResources,
                );

          final iconPath = projectConfig?.iconPath == null
              ? null
              : paths.joinAll([
                  project.root,
                  ...SwiftBuildHelpers.splitMixedPath(projectConfig!.iconPath!),
                ]);

          final hasCustomLaunch =
              (sourcePlist?.keys.any(
                    (k) =>
                        k == 'UILaunchScreen' ||
                        k.startsWith('UILaunchScreen~') ||
                        k == 'UILaunchStoryboardName' ||
                        k.startsWith('UILaunchStoryboardName~'),
                  ) ??
                  false) ||
              (compiledResources?.assetCatalogResult?.storyboardCompiled ??
                  false);

          await infoPlist.writeAppInfoPlist(
            bundleDir: stagingPath,
            bundleId: bundleId,
            executableName: executableName,
            productName: productName,
            minimumOsVersion: minimumOsVersion,
            sdkPath: toolchain.sdkPath,
            buildSettings: buildSettings,
            sourcePlist: sourcePlist,
            extraMetadata: resolvedEntitlements.plistMetadata,
            compiledResources: compiledResources?.assetCatalogResult,
            iconPath: iconPath,
            includeDefaultLaunchScreen: !hasCustomLaunch,
          );
          return bundleEntitlements;
        },
        postAssemble: (stagingPath) => target.postAssembleSign(
          stagingPath,
          bundleId: bundleId,
          log: runner.log,
        ),
      ),
    );

    return PackResult(
      outputPath: appPath,
      bundleId: bundleId,
      projectRoot: project.root,
    );
  }

  String _resolvePackageRoot(SwiftProject project, {required p.Context paths}) {
    final container = project.containerPath.trim();
    if (container.isEmpty) {
      return paths.normalize(project.root);
    }
    final resolvedContainer = paths.isAbsolute(container)
        ? paths.normalize(container)
        : paths.normalize(paths.join(project.root, container));
    return paths.dirname(resolvedContainer);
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
    required SwiftPods? pods,
    required String packageRoot,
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

    final packagePath = paths.normalize(packageRoot);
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
    await _syncPackageResolved(
      fromDir: packagePath,
      toWrapperDir: wrapperDir,
      fs: fs,
      paths: paths,
    );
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
      allowModuleWarmup: false,
      deploymentTarget: IosDeploymentTarget(
        minimumOsVersion,
        platform: target.buildPlatform,
      ),
      executableName: wrapperTarget,
      frameworkSearchPaths: pods?.products.frameworkPaths ?? const [],
      extraLinkerArguments: pods?.linkerArguments ?? const [],
      extraSwiftBuildArguments: pods?.swiftBuildArguments ?? const [],
      configuration: configuration,
    );
    return execResult;
  }

  Future<void> _syncPackageResolved({
    required String fromDir,
    required String toWrapperDir,
    required HostFileSystemInterface fs,
    required p.Context paths,
  }) async {
    final sourceResolved = paths.join(fromDir, 'Package.resolved');
    final destResolved = paths.join(toWrapperDir, 'Package.resolved');
    if (fs.file(sourceResolved).existsSync()) {
      await SwiftBuildHelpers.copyFileMaterialized(
        sourceResolved,
        destResolved,
        fileSystem: fs,
        paths: paths,
        log: runner.log,
      );
    } else if (fs.file(destResolved).existsSync()) {
      fs.file(destResolved).deleteSync();
    }
  }

  Future<void> _buildExtensions(
    List<SwiftExtensionConfig> extensions, {
    required SwiftProject project,
    required String packageRoot,
    required SwiftPmManifestInfo manifest,
    required SwiftPmWorkspace workspace,
    required String appPath,
    required String appBundleId,
    required String minimumOsVersion,
    required SwiftPmBuildConfiguration swiftPmConfig,
    required String carCacheDir,
    required Map<String, Map<String, Object?>> bundleEntitlements,
  }) async {
    final fs = runner.host.fileSystem;
    final paths = runner.host.paths.context;
    final pluginsDir = paths.join(appPath, 'PlugIns');
    fs.directory(pluginsDir).createSync(recursive: true);

    final packagePath = paths.normalize(packageRoot);
    final packageIdentity = paths.basename(packagePath).toLowerCase();

    for (final ext in extensions) {
      final extProduct = _findExtensionProduct(manifest, ext.product);
      final targetInfos = _findExtensionTargets(manifest, ext.product);
      final hasEntry = _extensionHasExplicitEntryPoint(
        ext.product,
        packageRoot: packagePath,
        targetInfos: targetInfos,
        fs: fs,
        paths: paths,
      );
      final extraLinkerArguments = <String>[
        '-rpath',
        '@executable_path/../../Frameworks',
        '-application_extension',
        if (!hasEntry) ...['-e', '_NSExtensionMain'],
      ];

      final SwiftPmExecutableResult extExecResult;
      if (extProduct?.kind == SwiftPmProductKind.executable) {
        extExecResult = await swiftPmBuilder.buildExecutable(
          workspace: workspace,
          packageDir: packagePath,
          productName: ext.product,
          deploymentTarget: IosDeploymentTarget(
            minimumOsVersion,
            platform: target.buildPlatform,
          ),
          executableName: ext.product,
          configuration: swiftPmConfig,
          allowModuleWarmup: false,
          extraLinkerArguments: extraLinkerArguments,
        );
      } else {
        extExecResult = await _buildExtensionWrapper(
          packageRoot: packagePath,
          packageIdentity: packageIdentity,
          productName: ext.product,
          workspace: workspace,
          minimumOsVersion: minimumOsVersion,
          configuration: swiftPmConfig,
          extraLinkerArguments: extraLinkerArguments,
        );
      }

      final extBundleDir = paths.join(pluginsDir, '${ext.product}.appex');
      if (fs.directory(extBundleDir).existsSync()) {
        fs.directory(extBundleDir).deleteSync(recursive: true);
      }
      fs.directory(extBundleDir).createSync(recursive: true);
      final extBinaryPath = paths.join(extBundleDir, ext.product);
      await SwiftBuildHelpers.copyFileMaterialized(
        extExecResult.executablePath,
        extBinaryPath,
        fileSystem: fs,
        paths: paths,
        log: runner.log,
      );
      runner.makeExecutable(extBinaryPath);

      await assembler.embedSwiftPmExecutableResult(
        extExecResult,
        appPath: extBundleDir,
        frameworksAppPath: appPath,
        moduleName: SwiftBuildHelpers.sanitizeModuleName(ext.product),
        minimumOsVersion: minimumOsVersion,
        sdkVersion: toolchain.sdkVersion,
        carCacheDirectory: carCacheDir,
      );

      if (ext.resources.isNotEmpty) {
        await resources.compileAndStage(
          resourcePaths: const [],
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
        'MARKETING_VERSION': '1.0',
        'CURRENT_PROJECT_VERSION': '1',
        'DEVELOPMENT_LANGUAGE': 'en',
        'TARGET_NAME': ext.product,
        'SRCROOT': project.root,
        'PROJECT_DIR': project.root,
      };
      final extEntitlementsPath = ext.entitlementsPath == null
          ? null
          : paths.joinAll([
              project.root,
              ...SwiftBuildHelpers.splitMixedPath(ext.entitlementsPath!),
            ]);
      final extEntitlements = assembler.resolveEntitlements(
        projectRoot: project.root,
        appName: ext.product,
        explicitEntitlementsPath: extEntitlementsPath,
        allowSearchFallback: false,
        variables: extSettings,
        subject: ext.product,
      );
      if (extEntitlements.appGroups.isNotEmpty) {
        extSettings.putIfAbsent(
          'CUSTOM_GROUP_ID',
          () => extEntitlements.appGroups.first,
        );
      }
      if (extEntitlements.entitlements.isNotEmpty) {
        bundleEntitlements[paths.relative(extBundleDir, from: appPath)] =
            extEntitlements.entitlements;
      }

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
        extraMetadata: extEntitlements.plistMetadata,
      );
    }
  }

  Future<SwiftPmExecutableResult> _buildExtensionWrapper({
    required String packageRoot,
    required String packageIdentity,
    required String productName,
    required SwiftPmWorkspace workspace,
    required String minimumOsVersion,
    required SwiftPmBuildConfiguration configuration,
    required List<String> extraLinkerArguments,
  }) async {
    final fs = runner.host.fileSystem;
    final paths = runner.host.paths.context;
    final sanitized = SwiftBuildHelpers.sanitizeModuleName(productName);
    final wrapperTarget = '${sanitized}ExtWrapper';
    final wrapperDir = paths.join(workspace.packages, '$sanitized-ext');
    final wrapperSourcesDir = paths.join(wrapperDir, 'Sources', wrapperTarget);
    fs.directory(wrapperSourcesDir).createSync(recursive: true);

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
        .package(path: "${_escapeSwift(packageRoot)}"),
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
    await _syncPackageResolved(
      fromDir: packageRoot,
      toWrapperDir: wrapperDir,
      fs: fs,
      paths: paths,
    );
    await fs
        .file(paths.join(wrapperSourcesDir, 'stub.c'))
        .writeAsString(
          '// Entry-point wrapper stub for iOS app extension.\n',
          flush: true,
        );

    final result = await swiftPmBuilder.buildExecutable(
      workspace: workspace,
      packageDir: wrapperDir,
      productName: wrapperTarget,
      allowModuleWarmup: false,
      deploymentTarget: IosDeploymentTarget(
        minimumOsVersion,
        platform: target.buildPlatform,
      ),
      executableName: wrapperTarget,
      configuration: configuration,
      extraLinkerArguments: extraLinkerArguments,
    );
    return result;
  }

  SwiftPmProductInfo? _findExtensionProduct(
    SwiftPmManifestInfo manifest,
    String productName,
  ) {
    for (final product in manifest.products) {
      if (product.name == productName) return product;
    }
    return null;
  }

  List<SwiftPmTargetInfo> _findExtensionTargets(
    SwiftPmManifestInfo manifest,
    String productOrTarget,
  ) {
    final result = <SwiftPmTargetInfo>[];
    for (final product in manifest.products) {
      if (product.name == productOrTarget && product.targets.isNotEmpty) {
        for (final targetName in product.targets) {
          for (final t in manifest.targets) {
            if (t.name == targetName && !result.contains(t)) {
              result.add(t);
            }
          }
        }
      }
    }
    if (result.isEmpty) {
      for (final t in manifest.targets) {
        if (t.name == productOrTarget) result.add(t);
      }
    }
    return result;
  }

  bool _extensionHasExplicitEntryPoint(
    String productName, {
    required String packageRoot,
    required List<SwiftPmTargetInfo> targetInfos,
    required HostFileSystemInterface fs,
    required p.Context paths,
  }) {
    final sourceRoots = <String>{};
    if (targetInfos.isEmpty) {
      final candidate = _resolveExtensionSourceDir(
        packageRoot,
        targetName: productName,
        declaredPath: null,
        paths: paths,
      );
      if (fs.directory(candidate).existsSync()) {
        sourceRoots.add(candidate);
      }
    } else {
      for (final info in targetInfos) {
        final candidate = _resolveExtensionSourceDir(
          packageRoot,
          targetName: info.name,
          declaredPath: info.path,
          paths: paths,
        );
        if (fs.directory(candidate).existsSync()) {
          sourceRoots.add(candidate);
        }
      }
    }
    for (final root in sourceRoots) {
      final sources = _collectExtensionSources(root, fs: fs, paths: paths);
      if (SwiftBuildHelpers.hasExplicitEntryPoint(
        swiftFiles: sources.swiftFiles,
        cStyleFiles: [
          ...sources.objcFiles,
          ...sources.objcxxFiles,
          ...sources.cFiles,
          ...sources.cxxFiles,
        ],
        fileSystem: fs,
        paths: paths,
      )) {
        return true;
      }
    }
    return false;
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
    final normalizedRoot = paths.normalize(sourceRoot);
    final dir = fs.directory(normalizedRoot);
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

    void scan(String logicalDir) {
      final entries =
          fs.directory(logicalDir).listSync(followLinks: false).toList()..sort(
            (a, b) => paths.basename(a.path).compareTo(paths.basename(b.path)),
          );
      for (final entry in entries) {
        final name = paths.basename(entry.path);
        final childPath = paths.join(logicalDir, name);
        if (entry is Directory) {
          scan(childPath);
        } else if (entry is File) {
          switch (paths.extension(name).toLowerCase()) {
            case '.swift':
              swiftFiles.add(childPath);
            case '.m':
              objcFiles.add(childPath);
            case '.mm':
              objcxxFiles.add(childPath);
            case '.c':
              cFiles.add(childPath);
            case '.cpp' || '.cc' || '.cxx':
              cxxFiles.add(childPath);
          }
        }
      }
    }

    scan(normalizedRoot);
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
