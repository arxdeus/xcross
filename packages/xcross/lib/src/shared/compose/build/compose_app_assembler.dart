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
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/apple/app_resource_compiler.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog_reader.dart';
import 'package:xcross/src/shared/artifact/app_capabilities.dart';
import 'package:xcross/src/shared/artifact/app_entitlements.dart';
import 'package:xcross/src/shared/compose/build/compose_entitlements.dart';
import 'package:xcross/src/shared/compose/build/compose_info_plist.dart';
import 'package:xcross/src/shared/compose/compose_ios_constants.dart';
import 'package:xcross/src/shared/compose/project/ios_app_config.dart';
import 'package:xcross/src/shared/compose/project/kmp_project.dart';
import 'package:xcross/src/shared/compose/swiftpm/host_package_link.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/flutter/build/bundle_pkg_info.dart';
import 'package:xcross/src/shared/flutter/build/ios_bundle_resources.dart';
import 'package:xcross/src/shared/flutter/project/pbx_project_reader.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';
import 'package:xcross/src/shared/swiftpm/product_embedder.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:xcross/src/shared/swiftpm/static_framework_stubs.dart';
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
       _finishBundle =
           finishBundle ?? ((path) => target.finishBundle(path, runner));

  final ComposeTarget<T> target;
  final ProcessRunner<T> runner;
  final Log log;

  /// The platform SDK the app is built against (`<S>.sdk` inside the
  /// Darwin SDK), the source of the Swift back-deployment libraries. Null
  /// leaves any the app links unembedded, with a warning.
  final String? sdkPath;
  final ComposeCopyDirectory _copyDirectory;
  final ComposeMakeExecutable _makeExecutable;
  final ComposeRenameDirectory _renameDirectory;
  final ComposeSignSimulator _finishBundle;

  Future<String> assemble({
    required KmpProject project,
    required String runnerPath,
    required String frameworkPath,
    HostPackageLink? packages,
  }) async {
    final runner = target.host.fileSystem.file(runnerPath);
    if (!runner.existsSync()) {
      throw XcrossError('Runner binary not found: $runnerPath');
    }
    final framework = target.host.fileSystem.directory(frameworkPath);
    if (!framework.existsSync()) {
      throw XcrossError('Compose framework not found: $frameworkPath');
    }
    final frameworkBinary = target.host.fileSystem.file(
      p.join(frameworkPath, project.baseName),
    );
    if (!frameworkBinary.existsSync()) {
      throw XcrossError(
        'Compose framework binary not found: ${frameworkBinary.path}',
      );
    }

    final outputDir = p.join(project.root, 'build', target.outputDirectory);
    final outputDirectory = target.host.fileSystem.directory(outputDir);
    final appPath = p.join(outputDir, '${project.appName}.app');
    await outputDirectory.create(recursive: true);

    final stagingContainer = await outputDirectory.createTemp(
      '.${project.appName}.staging.',
    );
    Directory? backupContainer;
    var preserveBackup = false;

    final stagingApp = p.join(stagingContainer.path, '${project.appName}.app');
    String? backupApp;

    try {
      await _buildStagedApp(
        project: project,
        runner: runner,
        framework: framework,
        stagingPath: stagingApp,
        packages: packages,
      );
      _validateStagedApp(
        project: project,
        appPath: stagingApp,
        packages: packages,
      );
      await _finishBundle(stagingApp);

      final finalDir = target.host.fileSystem.directory(appPath);
      if (finalDir.existsSync()) {
        backupContainer = await outputDirectory.createTemp(
          '.${project.appName}.backup.',
        );
        backupApp = p.join(backupContainer.path, '${project.appName}.app');
        await _renameDirectory(finalDir, backupApp);
        preserveBackup = true;
      }

      try {
        await _renameDirectory(
          target.host.fileSystem.directory(stagingApp),
          appPath,
        );
      } on Object catch (installError) {
        if (backupApp != null &&
            target.host.fileSystem.directory(backupApp).existsSync()) {
          try {
            await _renameDirectory(
              target.host.fileSystem.directory(backupApp),
              appPath,
            );
            preserveBackup = false;
            if (backupContainer!.existsSync()) {
              await backupContainer.delete(recursive: true);
            }
          } on Object catch (restoreError) {
            throw XcrossError(
              'Failed to install staged Compose app at $appPath and failed to restore previous app. '
              'Previous app backup preserved at ${backupContainer!.path}. '
              'Install error: $installError. Restore error: $restoreError',
            );
          }
        }
        rethrow;
      }

      preserveBackup = false;
      if (backupContainer != null && backupContainer.existsSync()) {
        await backupContainer.delete(recursive: true);
      }
      return appPath;
    } finally {
      if (stagingContainer.existsSync()) {
        await stagingContainer.delete(recursive: true);
      }
      if (!preserveBackup &&
          backupContainer != null &&
          backupContainer.existsSync()) {
        await backupContainer.delete(recursive: true);
      }
    }
  }

  Future<void> _buildStagedApp({
    required KmpProject project,
    required File runner,
    required Directory framework,
    required String stagingPath,
    HostPackageLink? packages,
  }) async {
    await target.host.fileSystem.directory(stagingPath).create(recursive: true);
    // What the app declares it needs. A profile only grants what the App ID has
    // switched on, so provisioning enables these before the profile is issued.
    final declared = ComposeEntitlements(target.host.fileSystem).read(
      project.root,
      project.appName,
      appDir: project.swiftAppDir,
      iosAppDir: project.iosAppDir,
    );
    final capabilities = AscCapabilities.forEntitlements(declared ?? const {});
    final runnerDest = p.join(stagingPath, 'Runner');
    await runner.copy(target.host.fileSystem.file(runnerDest).path);
    final minimumOsVersion =
        packages?.deploymentTarget ?? composeMinimumIosVersion;
    final infoPlist = ComposeInfoPlist(target.host.fileSystem, log).build(
      minimumOsVersion: minimumOsVersion,
      project: project,
      target: target.buildPlatform,
      extras: {
        // Read back at signing time, when the project may be long gone.
        if (capabilities.isNotEmpty) AppCapabilities.infoPlistKey: capabilities,
        // The profile grants some keys generically (`associated-domains: *`),
        // and the app's own values are what the runtime checks against.
        if (declared != null && declared.isNotEmpty)
          AppEntitlements.infoPlistKey: declared,
      },
    );
    final compiledPlist = await _compileAppResources(
      project: project,
      stagingPath: stagingPath,
      infoPlist: infoPlist,
      deploymentTarget: minimumOsVersion,
    );
    await target.host.fileSystem
        .file(p.join(stagingPath, 'Info.plist'))
        .writeAsString(compiledPlist);
    await target.host.fileSystem
        .file(p.join(stagingPath, BundlePkgInfo.fileName))
        .writeAsString(BundlePkgInfo.contentsFor(compiledPlist));

    // A static framework is linked into Runner, so there is nothing to embed;
    // copying it would ship a ~400 MB archive inside the .app for no reason.
    if (!project.isStaticFramework) {
      await target.host.fileSystem
          .directory(p.join(stagingPath, 'Frameworks'))
          .create(recursive: true);
      final frameworkDest = p.join(
        stagingPath,
        'Frameworks',
        '${project.baseName}.framework',
      );
      await _copyDirectory(
        framework,
        target.host.fileSystem.directory(frameworkDest),
      );
      _makeExecutable(p.join(frameworkDest, project.baseName));
    }

    await _copyComposeResources(
      project: project,
      frameworkPath: framework.path,
      stagingPath: stagingPath,
    );
    if (packages != null) {
      await _embedPackages(packages, stagingPath);
    }
    // After every binary is in place, as Xcode's "Copy Swift Standard
    // Libraries" step runs after "Embed Frameworks".
    await SwiftPmProductEmbedder(
      target.host.fileSystem,
      p.context,
      copier: RecursiveDirectoryCopier(
        fileSystem: target.host.fileSystem,
        paths: p.context,
      ),
    ).embedSwiftBackDeployLibraries(
      stagingPath,
      sdkName: target.buildPlatform.sdkName,
      sdkPath: sdkPath,
      warn: log.logWarn,
    );

    _makeExecutable(runnerDest);
  }

  /// Embeds the products of the host's Swift packages as Xcode does: each
  /// dynamic product as `Frameworks/<Product>.framework`, binary-target
  /// frameworks without headers and modules, stubs of statically linked
  /// binary frameworks, and resource bundles in the app root.
  Future<void> _embedPackages(
    HostPackageLink packages,
    String stagingPath,
  ) async {
    final files = target.host.fileSystem;
    final frameworksDir = p.join(stagingPath, 'Frameworks');
    await files.directory(frameworksDir).create(recursive: true);
    final copier = RecursiveDirectoryCopier(
      fileSystem: files,
      paths: p.context,
    );
    final embedder = SwiftPmProductEmbedder(files, p.context, copier: copier);
    final platform = target.buildPlatform;
    final sdkName = platform.sdkName;
    final build = packages.build;
    await embedder.copyPluginLibraries(
      build.dynamicProducts,
      frameworksDir,
      infoPlist: (product) => composePlatformPlist(
        swiftPmDynamicProductInfoPlist(
          product,
          deploymentTarget: packages.deploymentTarget,
          device: sdkName.startsWith('iphoneos'),
        ),
        platform,
      ),
    );
    await embedder.copyMissingFrameworks(build.frameworkPaths, frameworksDir);
    await StaticFrameworkStubs(
      fileSystem: files,
      paths: p.context,
      copier: copier,
    ).embedLinked(
      build.dylibPaths,
      frameworksDir,
      simulator: !sdkName.startsWith('iphoneos'),
      sdkVersion: composePlistSdkVersion,
    );
    await embedder.copyResourceBundles(
      build.resourceBundles,
      stagingPath,
      warn: log.logWarn,
      infoPlist: (bundle, region) => composePlatformPlist(
        swiftPmResourceBundleInfoPlist(
          bundle,
          developmentRegion: region,
          deploymentTarget: packages.deploymentTarget,
          device: sdkName.startsWith('iphoneos'),
          paths: p.context,
        ),
        platform,
      ),
    );
  }

  /// Compiles the iOS app's `Assets.xcassets` into `Assets.car` and loose app
  /// icons, as Xcode's `actool` step would, and returns [infoPlist] with the
  /// icon keys. A Compose app has no launch storyboard: its Info.plist keeps
  /// the `UILaunchScreen` it declares (an empty one by default).
  Future<String> _compileAppResources({
    required KmpProject project,
    required String stagingPath,
    required String infoPlist,
    required String deploymentTarget,
  }) async {
    final staged = await _stageXcodeResources(project, stagingPath);
    final plist = staged == null
        ? infoPlist
        : _withoutSkippedLaunchStoryboard(infoPlist, staged.storyboards);
    final fallback = _assetCatalog(project);
    final catalogs = staged != null && staged.assetCatalogs.isNotEmpty
        ? staged.assetCatalogs
        : [?fallback];
    launchScreenAssetWarnings(
      infoPlist: plist,
      catalogs: catalogs,
      reader: AssetCatalogReader(target.host.fileSystem, p.context),
    ).forEach(log.logWarn);
    if (catalogs.isEmpty) return plist;
    final settings = project.iosConfig?.buildSettings ?? const {};
    final compiled =
        await AppResourceCompiler(
          fileSystem: target.host.fileSystem,
          paths: p.context,
          log: log,
        ).compile(
          bundleDir: stagingPath,
          infoPlistXml: plist,
          catalogs: catalogs,
          deploymentTarget: deploymentTarget,
          appIconName: settings['ASSETCATALOG_COMPILER_APPICON_NAME'],
          alternateAppIconNames:
              (settings['ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES'] ?? '')
                  .split(RegExp(r'\s+'))
                  .where((n) => n.isNotEmpty)
                  .toList(),
          includeAllAppIcons:
              settings['ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS'] ==
              'YES',
          accentColorName:
              settings['ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME'],
          deviceFamilies: AppResourceCompiler.deviceFamiliesOf(plist),
        );
    return compiled;
  }

  /// Lists a warning for every `UILaunchScreen` color or image name (in the
  /// plain key and its `~iphone`/`~ipad` variants) that no catalog in
  /// [catalogs] defines. iOS silently falls back to a blank launch screen when
  /// a named set is missing from `Assets.car`, so the build only warns.
  @visibleForTesting
  static List<String> launchScreenAssetWarnings({
    required String infoPlist,
    required List<String> catalogs,
    required AssetCatalogReader reader,
  }) {
    final Object? root;
    try {
      root = PropertyListSerialization.propertyListWithString(infoPlist);
    } on Object {
      return const [];
    }
    if (root is! Map) return const [];
    final screens = [
      for (final MapEntry(:key, :value) in root.entries)
        if (key is String &&
            (key == 'UILaunchScreen' || key.startsWith('UILaunchScreen~')) &&
            value is Map)
          value.cast<Object?, Object?>(),
    ];
    final wanted = [
      for (final screen in screens)
        for (final key in const ['UIColorName', 'UIImageName'])
          if (screen[key] case final String name when name.isNotEmpty)
            (key, name),
    ];
    if (wanted.isEmpty) return const [];
    final merged = AssetCatalog.merge('', [
      for (final catalog in catalogs) reader.read(catalog).catalog,
    ]);
    final where = catalogs.isEmpty
        ? 'the app has no asset catalog'
        : 'no ${catalogs.map(p.basename).join(', ')} defines it';
    final warnings = <String>{};
    for (final (key, name) in wanted) {
      final isColor = key == 'UIColorName';
      final found = isColor
          ? merged.colorSet(name) != null
          : merged.imageSet(name) != null;
      if (found) continue;
      warnings.add(
        'UILaunchScreen $key $name has no ${isColor ? 'color' : 'image'} '
        'set ($where). The launch screen '
        '${isColor ? 'uses the default background' : 'shows no image'}.',
      );
    }
    return warnings.toList();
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
    for (final storyboard in staged.storyboards) {
      log.logWarn('Skipping uncompiled storyboard: $storyboard');
    }
    return StagedIosResources(
      assetCatalogs: [
        for (final catalog in staged.assetCatalogs)
          if (p.basename(catalog) != 'Preview Assets.xcassets') catalog,
      ],
      storyboards: staged.storyboards,
    );
  }

  String _withoutSkippedLaunchStoryboard(
    String infoPlist,
    List<String> skipped,
  ) {
    if (skipped.isEmpty) return infoPlist;
    final plist = PropertyListSerialization.propertyListWithString(infoPlist);
    if (plist is! Map) return infoPlist;
    final launch = plist['UILaunchStoryboardName'];
    if (launch is! String ||
        !skipped.any((s) => p.basenameWithoutExtension(s) == launch)) {
      return infoPlist;
    }
    log.logWarn(
      'Dropping UILaunchStoryboardName $launch: its storyboard is not '
      'compiled, so UILaunchScreen is used instead.',
    );
    final updated = <String, Object>{
      for (final MapEntry(:key, :value) in plist.entries)
        if (key != 'UILaunchStoryboardName') key as String: value as Object,
    };
    updated.putIfAbsent('UILaunchScreen', () => <String, Object>{});
    return PropertyListSerialization.stringWithPropertyList(updated);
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
          in packages?.build.dynamicProducts ?? const <SwiftPmDynamicProduct>[])
        p.join(appPath, 'Frameworks', product.frameworkName, product.name),
    ];
    for (final path in requiredFiles) {
      if (!target.host.fileSystem.file(path).existsSync()) {
        throw XcrossError('Staged Compose app is incomplete: missing $path');
      }
    }
  }
}
