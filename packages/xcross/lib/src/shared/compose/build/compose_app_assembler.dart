// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:apple_developer_kit/shared/appstoreconnect/asc_capabilities.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/app_resource_compiler.dart';
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/apple/bundle/apple_app_bundle_assembler.dart';
import 'package:xcross/src/shared/apple/bundle/apple_bundle_embedder.dart';
import 'package:xcross/src/shared/apple/bundle/apple_resource_stager.dart';
import 'package:xcross/src/shared/apple/bundle/staged_directory_swap.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_pipeline.dart';
import 'package:xcross/src/shared/apple/platform/sdk_plist_metadata.dart';
import 'package:xcross/src/shared/apple/xcodeproj/ios_bundle_resources.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/artifact/app_capabilities.dart';
import 'package:xcross/src/shared/artifact/app_entitlements.dart';
import 'package:xcross/src/shared/cocoapods/pod_resources.dart';
import 'package:xcross/src/shared/compose/build/compose_entitlements.dart';
import 'package:xcross/src/shared/compose/build/compose_info_plist.dart';
import 'package:xcross/src/shared/compose/compose_ios_constants.dart';
import 'package:xcross/src/shared/compose/project/ios_app_config.dart';
import 'package:xcross/src/shared/compose/project/kmp_project.dart';
import 'package:xcross/src/shared/compose/swiftpm/host_package_link.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:xcross/src/target/shared/compose/compose_target.dart';

@internal
typedef ComposeCopyDirectory =
    Future<void> Function(Directory source, Directory destination);

@internal
typedef ComposeMakeExecutable = void Function(String path);

@internal
typedef ComposeSignSimulator = Future<void> Function(String appPath);

@internal
typedef ComposeRenameDirectory =
    Future<Directory> Function(Directory source, String newPath);

Future<void> _copyDirectoryNoSymlinks(
  Directory source,
  Directory destination,
  HostFileSystemInterface files,
) async {
  await destination.create(recursive: true);
  await for (final entity in source.list(followLinks: false)) {
    final target = p.join(destination.path, p.basename(entity.path));
    if (entity is Link) continue;
    if (entity is Directory) {
      await _copyDirectoryNoSymlinks(entity, files.directory(target), files);
    } else if (entity is File) {
      await files.directory(p.dirname(target)).create(recursive: true);
      await entity.copy(files.file(target).path);
    }
  }
}

@internal
final class ComposeAppAssembler<T extends PlatformHostInterface> {
  ComposeAppAssembler(
    this.target,
    this.runner, {
    required this.log,
    this.sdkPath,
  }) : _copyDirectory = ((source, destination) => _copyDirectoryNoSymlinks(
         source,
         destination,
         target.host.fileSystem,
       )),
       _makeExecutable = runner.makeExecutable,
       _renameDirectory = ((source, newPath) =>
           source.rename(target.host.fileSystem.directory(newPath).path)),
       _hasCustomRename = false,
       _finishBundle = ((path) => target.finishBundle(path, runner));
  ComposeAppAssembler.withSeams(
    this.target,
    this.runner, {
    required this.log,
    this.sdkPath,
    ComposeCopyDirectory? copyDirectory,
    ComposeMakeExecutable? makeExecutable,
    ComposeRenameDirectory? renameDirectory,
    ComposeSignSimulator? finishBundle,
  }) : _copyDirectory =
           copyDirectory ??
           ((source, destination) => _copyDirectoryNoSymlinks(
             source,
             destination,
             target.host.fileSystem,
           )),
       _makeExecutable = makeExecutable ?? runner.makeExecutable,
       _renameDirectory =
           renameDirectory ??
           ((source, newPath) =>
               source.rename(target.host.fileSystem.directory(newPath).path)),
       _hasCustomRename = renameDirectory != null,
       _finishBundle =
           finishBundle ?? ((path) => target.finishBundle(path, runner));

  final ComposeTarget<T> target;
  final ProcessRunner<T> runner;
  final Log log;

  /// The platform SDK the app is built against (`<S>.sdk` inside the
  /// Darwin SDK), the source of the Swift back-deployment libraries. Null
  /// leaves any the app links unembedded, with a warning.
  final String? sdkPath;

  /// `DTSDKName`/`DTXcode`/... from [sdkPath], or the fallback constants.
  late final SdkPlistMetadata _sdkMetadata = switch (sdkPath) {
    final path? => SdkPlistMetadata.load(
      target.host.fileSystem,
      p.context,
      path,
    ),
    null => const SdkPlistMetadata(),
  };
  final ComposeCopyDirectory _copyDirectory;
  final ComposeMakeExecutable _makeExecutable;
  final ComposeRenameDirectory _renameDirectory;
  final bool _hasCustomRename;
  final ComposeSignSimulator _finishBundle;

  Future<String> assemble({
    required KmpProject project,
    required String runnerPath,
    required String frameworkPath,
    HostPackageLink? packages,
    String? deploymentTarget,
  }) async {
    final files = target.host.fileSystem;
    final runnerFile = files.file(runnerPath);
    if (!runnerFile.existsSync()) {
      throw XcrossError('Runner binary not found: $runnerPath');
    }
    final framework = files.directory(frameworkPath);
    if (!framework.existsSync()) {
      throw XcrossError('Compose framework not found: $frameworkPath');
    }
    final frameworkBinary = files.file(p.join(frameworkPath, project.baseName));
    if (!frameworkBinary.existsSync()) {
      throw XcrossError(
        'Compose framework binary not found: ${frameworkBinary.path}',
      );
    }

    final outputDir = p.join(project.root, 'build', target.outputDirectory);
    final appPath = p.join(outputDir, '${project.appName}.app');
    final platform = target.buildPlatform;
    final sdkName = platform.sdkName;
    final minimumOsVersion =
        packages?.deploymentTarget ??
        deploymentTarget ??
        composeMinimumIosVersion;

    final assembler = AppleAppBundleAssembler(
      fileSystem: files,
      paths: p.context,
      copier: RecursiveDirectoryCopier(fileSystem: files, paths: p.context),
      log: log,
      rename: _hasCustomRename
          ? (source, destination) async {
              await _renameDirectory(source, destination);
            }
          : null,
      failurePolicy: SwapFailurePolicy.restoreBackup,
      retryDelays: _hasCustomRename ? const [] : null,
    );

    final assembled = await assembler.assemble(
      AppleBundleSpec(
        destinationAppPath: appPath,
        executableSourcePath: runnerPath,
        executableName: 'Runner',
        sdkName: sdkName,
        sdkPath: sdkPath,
        makeExecutable: _makeExecutable,
        onWarning: log.logWarn,
        dynamicFrameworks: packages?.pods?.dynamicFrameworks ?? const [],
        dynamicLibraries: packages?.pods?.dynamicLibraries ?? const [],
        embedsEntitlements: target.embedsEntitlements,
        stageCustomContents: (stagingPath) async {
          if (!project.isStaticFramework) {
            await files
                .directory(p.join(stagingPath, 'Frameworks'))
                .create(recursive: true);
            final frameworkDest = p.join(
              stagingPath,
              'Frameworks',
              '${project.baseName}.framework',
            );
            await _copyDirectory(framework, files.directory(frameworkDest));
            _makeExecutable(p.join(frameworkDest, project.baseName));
          }
          await _copyComposeResources(
            project: project,
            frameworkPath: framework.path,
            stagingPath: stagingPath,
          );
        },
        swiftPm: packages == null
            ? null
            : AppleSwiftPmEmbedding(
                libraryPaths: packages.build?.dylibPaths ?? const [],
                dynamicProducts: packages.build?.dynamicProducts ?? const [],
                frameworkPaths: packages.build?.frameworkPaths ?? const [],
                resourceBundles: [
                  ...?packages.build?.resourceBundles,
                  ...packages.podBundles,
                ],
                deploymentTarget: packages.deploymentTarget,
                sdkName: sdkName,
                sdkVersion: _sdkMetadata.sdkVersion(platform),
                device: sdkName.startsWith('iphoneos'),
                dynamicProductInfoPlist: (product) => composePlatformPlist(
                  swiftPmDynamicProductInfoPlist(
                    product,
                    deploymentTarget: packages.deploymentTarget,
                    device: sdkName.startsWith('iphoneos'),
                  ),
                  platform,
                  _sdkMetadata,
                ),
                resourceBundleInfoPlist: (bundle, region) =>
                    composePlatformPlist(
                      swiftPmResourceBundleInfoPlist(
                        bundle,
                        developmentRegion: region,
                        deploymentTarget: packages.deploymentTarget,
                        device: sdkName.startsWith('iphoneos'),
                        paths: p.context,
                      ),
                      platform,
                      _sdkMetadata,
                    ),
              ),
        stageResourcesAndInfoPlist: (stagingPath) async {
          Map<String, Object?>? declared;
          var capabilities = const <String>[];
          if (target.embedsEntitlements) {
            final iosApp = project.iosAppDir;
            final xcodeProject = iosApp == null
                ? null
                : PbxProjectReader(
                    files,
                    p.context,
                  ).findParsedPbxprojIn(iosApp)?.project;
            final entitlementSettings = <String, String>{
              ...?project.iosConfig?.buildSettings,
              'PRODUCT_BUNDLE_IDENTIFIER': project.bundleId,
              'PRODUCT_NAME': project.appName,
            };
            declared = ComposeEntitlements(files, warn: log.logWarn).read(
              project.root,
              project.appName,
              appDir: project.swiftAppDir,
              iosAppDir: iosApp,
              project: xcodeProject,
              configuration: project.iosConfig?.configuration ?? 'Debug',
              expand: (value) => expandBuildSettings(
                value,
                entitlementSettings,
                preserveUnknown: true,
              ),
            );
            capabilities = AscCapabilities.forEntitlements(
              declared ?? const {},
            );
          }

          final plists = ComposeInfoPlist(files, log);
          final context = plists.context(
            minimumOsVersion: minimumOsVersion,
            sdk: _sdkMetadata,
            project: project,
            target: platform,
          );
          final infoPlist = plists.resolve(
            project: project,
            context: context,
            extras: {
              if (target.embedsEntitlements && capabilities.isNotEmpty)
                AppCapabilities.infoPlistKey: capabilities,
              if (target.embedsEntitlements &&
                  declared != null &&
                  declared.isNotEmpty)
                AppEntitlements.infoPlistKey: declared,
            },
          );
          final pipeline = InfoPlistPipeline(
            fileSystem: files,
            paths: p.context,
          );
          final resources = await _compileAppResources(
            podResources: packages?.podResources ?? const [],
            project: project,
            stagingPath: stagingPath,
            infoPlist: infoPlist,
            deploymentTarget: minimumOsVersion,
          );
          await pipeline.write(
            pipeline.finish(
              infoPlist,
              context: context,
              resources: resources,
              bundleDir: stagingPath,
            ),
            stagingPath,
          );

          if (target.embedsEntitlements &&
              declared != null &&
              declared.isNotEmpty) {
            return {'': declared};
          }
          return const {};
        },
        validateStagedBundle: (stagingPath) => _validateStagedApp(
          project: project,
          appPath: stagingPath,
          packages: packages,
        ),
        postAssemble: _finishBundle,
      ),
    );
    return assembled;
  }

  Future<AppResourceResult?> _compileAppResources({
    required List<SwiftPmBundleResource> podResources,
    required KmpProject project,
    required String stagingPath,
    required InfoPlistDict infoPlist,
    required String deploymentTarget,
  }) async {
    final staged = await _stageXcodeResources(project, stagingPath);
    final fallback = _assetCatalog(project);
    final settings = project.iosConfig?.buildSettings ?? const {};
    final stager = AppleResourceStager(
      fileSystem: target.host.fileSystem,
      paths: p.context,
      log: log,
    );
    final compiled = await stager.compileXcodeResources(
      staged: withPodCatalogs(
        staged ?? const StagedIosResources(),
        podResources,
      ),
      bundleDir: stagingPath,
      infoPlist: infoPlist,
      deploymentTarget: deploymentTarget,
      moduleName: 'Runner',
      appIconName: settings['ASSETCATALOG_COMPILER_APPICON_NAME'],
      alternateAppIconNames:
          (settings['ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES'] ?? '')
              .split(RegExp(r'\s+'))
              .where((n) => n.isNotEmpty)
              .toList(),
      includeAllAppIcons:
          settings['ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS'] == 'YES',
      accentColorName:
          settings['ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME'],
      fallbackCatalogs: [?fallback],
      warnUncompiledStoryboards: true,
    );
    await stagePodResources(
      stager,
      stagingPath,
      podResources,
      deploymentTarget,
    );
    return compiled;
  }

  Future<StagedIosResources?> _stageXcodeResources(
    KmpProject project,
    String stagingPath,
  ) async {
    final iosApp = project.iosAppDir;
    if (project.entryKind != KmpEntryKind.swiftApp || iosApp == null) {
      return null;
    }
    final files = target.host.fileSystem;
    final reader = PbxProjectReader(files, p.context);
    if (reader.findPbxprojIn(iosApp) == null) return null;
    final staged =
        await IosBundleResources(
          files,
          p.context,
          reader,
          copier: RecursiveDirectoryCopier(fileSystem: files, paths: p.context),
        ).stage(
          projectRoot: project.root,
          bundleDir: stagingPath,
          configuration: project.iosConfig?.configuration ?? 'Debug',
          iosDirectory: iosApp,
          skipDevelopmentAssets: true,
          warn: log.logWarn,
        );
    return StagedIosResources(
      assetCatalogs: [
        for (final catalog in staged.assetCatalogs)
          if (p.basename(catalog) != 'Preview Assets.xcassets') catalog,
      ],
      storyboards: staged.storyboards,
      xcstringsFiles: staged.xcstringsFiles,
      xibFiles: staged.xibFiles,
    );
  }

  /// The iOS app's asset catalog: beside its `@main` Swift file when known,
  /// otherwise in the `iosApp` layouts the Info.plist is looked for in.
  String? _assetCatalog(KmpProject project) {
    final files = target.host.fileSystem;
    final iosApp =
        project.iosAppDir ?? IosAppConfigLoader(files).directory(project.root);
    for (final directory in [
      ?project.swiftAppDir,
      if (iosApp != null) ...[p.join(iosApp, 'iosApp'), iosApp],
      p.join(project.root, 'iosApp', 'iosApp'),
      p.join(project.root, 'iosApp'),
    ]) {
      final catalog = p.join(directory, 'Assets.xcassets');
      if (files.directory(catalog).existsSync()) return catalog;
    }
    return null;
  }

  /// Copies the app's Compose resources in as `compose-resources/`.
  ///
  /// Compose Multiplatform keeps resources *outside* the framework. On iOS the
  /// bundle's `compose-resources/` directory plays the role that `assets/` plays
  /// on Android, so it holds the whole resources root —
  /// `compose-resources/composeResources/<package>/…` — which is what
  /// `DefaultIOsResourceReader` resolves against the main bundle. A
  /// hand-assembled bundle without it aborts
  /// on the first composition that touches a resource: a font read from the theme
  /// is enough to raise `MissingResourceException` inside `setContent` and kill
  /// the app at launch.
  Future<void> _copyComposeResources({
    required KmpProject project,
    required String frameworkPath,
    required String stagingPath,
  }) async {
    final source = _composeResourcesRoot(project, frameworkPath);
    if (source == null) {
      // A project with no resources is normal and stages nothing. One that has
      // them but whose layout was not recognised would instead ship a bundle
      // that dies on its first resource read, with nothing in the build log to
      // connect the crash to this step - so say so here.
      if (_hasComposeResources(project)) {
        log.logWarn(
          'Compose resources were found under ${p.join(project.modulePath, 'build')} '
          'but not in a layout xcross recognises, so none were staged. The app '
          'will throw MissingResourceException on the first resource it reads.',
        );
      }
      return;
    }
    await _copyDirectory(
      source,
      target.host.fileSystem.directory(
        p.join(stagingPath, 'compose-resources'),
      ),
    );
  }

  /// Whether Gradle produced Compose resources anywhere under the module's
  /// build directory, used only to tell "this project has none" apart from
  /// "this project has some and they were missed".
  bool _hasComposeResources(KmpProject project) {
    final buildDir = target.host.fileSystem.directory(
      p.join(project.modulePath, 'build'),
    );
    if (!buildDir.existsSync()) return false;
    try {
      return buildDir
          .listSync(recursive: true, followLinks: false)
          .whereType<Directory>()
          .any((entity) => p.basename(entity.path) == 'composeResources');
    } on FileSystemException {
      return false;
    }
  }

  /// Gradle's aggregated output for the built target — the only one that also
  /// carries resources contributed by dependencies (coil, koin, …). Returns the
  /// resources *root*, whose contents belong in the bundle: it is the directory
  /// holding `composeResources/`, not that directory itself.
  ///
  /// The framework is always linked for the device target `iosArm64`, so that
  /// target is used whatever the framework path looks like: the production
  /// builder hands over a copy under `build/xcross-ios/`, which names none. The
  /// scanning fallbacks skip simulator and x64 outputs, so a stale simulator
  /// build can never supply a device app's resources.
  Directory? _composeResourcesRoot(KmpProject project, String frameworkPath) {
    for (final candidate in target.resourceCandidates(
      project.modulePath,
      frameworkPath,
    )) {
      if (target.host.fileSystem
          .directory(p.join(candidate, 'composeResources'))
          .existsSync()) {
        return target.host.fileSystem.directory(candidate);
      }
    }
    return null;
  }

  void _validateStagedApp({
    required KmpProject project,
    required String appPath,
    HostPackageLink? packages,
  }) {
    final requiredFiles = [
      p.join(appPath, 'Runner'),
      p.join(appPath, 'Info.plist'),
      if (!project.isStaticFramework)
        p.join(
          appPath,
          'Frameworks',
          '${project.baseName}.framework',
          project.baseName,
        ),
      for (final product
          in packages?.build?.dynamicProducts ??
              const <SwiftPmDynamicProduct>[])
        p.join(appPath, 'Frameworks', product.frameworkName, product.name),
    ];
    for (final path in requiredFiles) {
      if (!target.host.fileSystem.file(path).existsSync()) {
        throw XcrossError('Staged Compose app is incomplete: missing $path');
      }
    }
  }
}
