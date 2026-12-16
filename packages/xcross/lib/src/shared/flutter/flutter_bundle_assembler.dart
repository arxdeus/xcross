// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:apple_developer_kit/shared/signing/adhoc_signer.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/app_resource_compiler.dart';
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/apple/build_settings/xcconfig.dart';
import 'package:xcross/src/shared/apple/bundle/apple_app_bundle_assembler.dart';
import 'package:xcross/src/shared/apple/bundle/apple_bundle_embedder.dart';
import 'package:xcross/src/shared/apple/bundle/apple_resource_stager.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_contributor.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_pipeline.dart';
import 'package:xcross/src/shared/apple/info_plist/privacy_tracking_domains.dart';
import 'package:xcross/src/shared/apple/info_plist/vm_service_discovery.dart';
import 'package:xcross/src/shared/apple/launch_screen/storyboardc/binary_plist.dart';
import 'package:xcross/src/shared/apple/mach_o_source_version.dart';
import 'package:xcross/src/shared/apple/platform/sdk_plist_metadata.dart';
import 'package:xcross/src/shared/apple/platform/xcode_build_metadata.dart';
import 'package:xcross/src/shared/apple/xcodeproj/ios_bundle_resources.dart';
import 'package:xcross/src/shared/artifact/embedded_extension.dart';
import 'package:xcross/src/shared/cocoapods/pod_resources.dart';
import 'package:xcross/src/shared/flutter/build/app_extension_builder.dart';
import 'package:xcross/src/shared/flutter/build/build_warnings.dart';
import 'package:xcross/src/shared/flutter/build/internal/aot_symbol_table.dart';
import 'package:xcross/src/shared/flutter/build/internal/native_asset_linkage.dart';
import 'package:xcross/src/shared/flutter/build/internal/runner_binary.dart';
import 'package:xcross/src/shared/flutter/build/ios_bundle_versions.dart';
import 'package:xcross/src/shared/flutter/build/xcode_configuration.dart';
import 'package:xcross/src/shared/flutter/constants.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:xcross/src/shared/swiftpm/static_framework_stubs.dart';

@internal
final class FlutterBundleAssembler<T extends PlatformHostInterface>
    implements FlutterAssembleStep<T> {
  FlutterBundleAssembler(this.context);
  final FlutterBuildContext<T> context;
  FlutterBuildRuntime<T> get runtime => context.runtime;
  String get projectRoot => context.projectRoot;
  String get bundleId => context.bundleId;
  String get appName => context.appName;
  FlutterBuildOptions get options => context.options;
  IosBundleVersions get _versions => context.versions;
  String get outputDirectory => runtime.policy.outputDirectory(projectRoot);
  @override
  Future<String> assemble(FlutterLinkedArtifacts linked) =>
      _assembleAndPersistBundle(
        appFramework: linked.compiled.appFramework,
        xcframework: linked.runner.xcframework,
        runnerBinary: linked.runner.runnerBinary,
        sdkName: linked.runner.sdkName,
        sdkPath: linked.runner.sdkPath,
        runner: linked.runner,
        pluginLibraries: [
          ...?linked.compiled.plugins?.dylibPaths,
          ...?linked.compiled.pods?.products.dynamicLibraries,
        ],
        pluginProducts: linked.compiled.plugins?.dynamicProducts ?? const [],
        pluginFrameworks: [
          ...?linked.compiled.plugins?.frameworkPaths,
          ...?linked.compiled.pods?.products.dynamicFrameworks,
        ],
        resourceBundles: [
          ...?linked.compiled.plugins?.resourceBundles,
          ...?linked.compiled.pods?.bundles,
        ],
        podResources: [
          ...?linked.compiled.plugins?.podResources,
          ...?linked.compiled.pods?.resources,
        ],
        nativeAssetFrameworks: linked.compiled.nativeAssets.frameworks,
        deploymentTarget: context.deploymentTarget,
        extensions: linked.extensions,
      );

  Future<String> _assembleAndPersistBundle({
    required String appFramework,
    required String xcframework,
    required String runnerBinary,
    required String sdkName,
    required String? sdkPath,
    required RunnerBinary runner,
    required List<String> pluginLibraries,
    required List<SwiftPmDynamicProduct> pluginProducts,
    required List<String> pluginFrameworks,
    required List<SwiftPmResourceBundle> resourceBundles,
    required List<SwiftPmBundleResource> podResources,
    required List<String> nativeAssetFrameworks,
    required IosDeploymentTarget deploymentTarget,
    required List<BuiltAppExtension> extensions,
  }) async {
    final paths = runtime.host.paths.context;
    final fileSystem = runtime.host.fileSystem;
    final bundleNames = <String>{};
    for (final bundle in resourceBundles) {
      final name = paths.basename(bundle.bundlePath);
      if (!bundleNames.add(name.toLowerCase())) {
        throw FlutterBuildError('Duplicate resource bundle: $name');
      }
    }
    final dest = paths.join(outputDirectory, '$appName.app');
    final warnings = context.warnings;
    final engineSlice = runtime.policy.selectEngineSlice(xcframework);
    final flutterFramework = paths.join(engineSlice, 'Flutter.framework');
    final build = sdkPath == null
        ? null
        : XcodeBuildMetadata.load(fileSystem, paths, sdkPath);
    final carCacheDirectory = runtime.policy.buildDirectory(
      projectRoot,
      'xcross-asset-catalog',
    );
    final device = sdkName.startsWith('iphoneos');

    final releaseDevice =
        device && options.buildMode == FlutterBuildMode.release;
    final generated = <String, String>{};
    String pluginPlist(String directory, String xml) {
      final result = runtime.policy.transformPlist(
        xml,
        sdkName: sdkName,
        build: build,
      );
      if (releaseDevice) generated[directory] = result;
      return result;
    }

    final assembler = AppleAppBundleAssembler(
      fileSystem: fileSystem,
      paths: paths,
      copier: runtime.directoryCopier,
      log: runtime.runner.log,
    );
    await assembler.assemble(
      AppleBundleSpec(
        destinationAppPath: dest,
        executableSourcePath: runnerBinary,
        executableName: 'Runner',
        sdkName: sdkName,
        sdkPath: sdkPath,
        stageCustomContents: (stagingAppDir) async {
          final frameworksDir = paths.join(stagingAppDir, 'Frameworks');
          await fileSystem.directory(frameworksDir).create(recursive: true);
          await runtime.directoryCopier.copy(
            flutterFramework,
            paths.join(frameworksDir, 'Flutter.framework'),
          );
          await runtime.directoryCopier.copy(
            appFramework,
            paths.join(frameworksDir, 'App.framework'),
          );
        },
        swiftPm: AppleSwiftPmEmbedding(
          linkerSignedStubs: releaseDevice,
          libraryPaths: pluginLibraries,
          dynamicProducts: pluginProducts,
          nativeAssetFrameworks: nativeAssetFrameworks,
          frameworkPaths: pluginFrameworks,
          resourceBundles: resourceBundles,
          deploymentTarget: deploymentTarget.version,
          sdkName: sdkName,
          sdkVersion: StaticFrameworkStubs.sdkVersionOf(sdkName),
          device: device,
          dynamicProductInfoPlist: (product) => pluginPlist(
            paths.join('Frameworks', product.frameworkName),
            swiftPmDynamicProductInfoPlist(
              product,
              deploymentTarget: deploymentTarget.version,
              device: device,
            ),
          ),
          resourceBundleInfoPlist: (bundle, region) => pluginPlist(
            paths.basename(bundle.bundlePath),
            swiftPmResourceBundleInfoPlist(
              bundle,
              developmentRegion: region,
              deploymentTarget: deploymentTarget.version,
              device: device,
              paths: paths,
            ),
          ),
          carCacheDirectory: carCacheDirectory,
          onEmbeddedFrameworks: (embedded) =>
              runtime.nativeAssetFrameworks.thinEmbedded(
                embedded,
                lipo: () => runtime.nativeTools.locateLlvmTool('llvm-lipo'),
              ),
        ),
        extensions: [
          for (final extension in extensions)
            AppleEmbeddedBundle(
              sourcePath: extension.bundlePath,
              bundleName: extension.extension.bundleName,
            ),
        ],
        alignAllMachOs: false,
        embedsEntitlements: runtime.policy.embedsEntitlements,
        skipNonMachOEntitlementTargets: false,
        refreshAdHocSignatures: true,
        makeExecutable: runtime.runner.makeExecutable,
        onWarning: runtime.runner.log.logWarn,
        onEmbeddedEntitlement: (binary) => runtime.runner.log.logTrace(
          'signed ad-hoc with entitlements: $binary',
        ),
        onRefreshedSignature: (binary) => runtime.runner.log.logTrace(
          'refreshed ad-hoc signature of $binary',
        ),
        stageResourcesAndInfoPlist: (stagingAppDir) async {
          if (releaseDevice) {
            for (final path in [
              paths.join(stagingAppDir, 'Runner'),
              for (final product in pluginProducts)
                paths.join(
                  stagingAppDir,
                  'Frameworks',
                  product.frameworkName,
                  product.name,
                ),
            ]) {
              final binary = fileSystem.file(path);
              if (!binary.existsSync()) continue;
              final bytes = await binary.readAsBytes();
              final reordered =
                  pluginProducts.any((product) => product.promoted) &&
                  orderSwiftPmRuntimeDylibs(bytes);
              if (emitDefaultSourceVersion(bytes) || reordered) {
                await binary.writeAsBytes(bytes);
              }
            }
          }
          for (final entry in generated.entries) {
            final directory = paths.join(stagingAppDir, entry.key);
            final file = fileSystem.file(paths.join(directory, 'Info.plist'));
            if (fileSystem
                    .directory(paths.join(directory, '_CodeSignature'))
                    .existsSync() ||
                !file.existsSync() ||
                utf8.decode(await file.readAsBytes(), allowMalformed: true) !=
                    entry.value) {
              continue;
            }
            await file.writeAsBytes(_binaryInfoPlist(entry.value));
          }
          final staged = await runtime.resources.stage(
            projectRoot: projectRoot,
            bundleDir: stagingAppDir,
            configuration: context.xcodeConfiguration,
            warn: (message) => warnings.warn(
              'build.resource_missing',
              subject: message,
              message: message,
              hint:
                  'Restore the file or remove its stale Xcode project reference.',
            ),
          );
          final xml = await _writeInfoPlist(
            stagingAppDir,
            deploymentTarget: deploymentTarget,
            sdkName: sdkName,
            sdkPath: sdkPath,
            runner: runner,
            resources: withPodCatalogs(staged, podResources),
            podResources: podResources,
            warnings: warnings,
          );
          if (releaseDevice) {
            await fileSystem
                .file(paths.join(stagingAppDir, 'Info.plist'))
                .writeAsBytes(_binaryInfoPlist(xml));
          }
          if (device && options.buildMode.isPrecompiled) {
            for (final name in [
              'App.framework',
              if (releaseDevice) 'Flutter.framework',
              if (releaseDevice) ...nativeAssetFrameworks.map(paths.basename),
            ]) {
              final framework = paths.join(stagingAppDir, 'Frameworks', name);
              await runtime.signatures.refresh(framework);
              await AdHocSigner.signFramework(
                runtime.host,
                framework,
                universal: releaseDevice && name != 'Flutter.framework',
                prepareForSigning: releaseDevice && name == 'App.framework'
                    ? AotSymbolTable.prepare
                    : null,
              );
            }
          }
          if (!runtime.policy.embedsEntitlements) return const {};
          final entitled = runtime.entitlements.resolve(
            projectRoot: projectRoot,
            bundleDir: stagingAppDir,
            configuration: context.xcodeConfiguration,
          );
          return {
            for (final item in entitled)
              paths.equals(item.bundlePath, stagingAppDir)
                      ? ''
                      : paths.relative(item.bundlePath, from: stagingAppDir):
                  item.entitlements,
          };
        },
      ),
    );
    await _publishDebugSymbols(
      appFramework: appFramework,
      engineSlice: engineSlice,
      nativeAssetFrameworks: nativeAssetFrameworks,
    );
    if (warnings.takeSummary() case final summary?) {
      runtime.runner.log.logInfo(summary);
    }

    return dest;
  }

  /// Replaces the dSYMs beside the `.app` with those of this build, as
  /// `flutter build ios` leaves them: `App.framework.dSYM`, the engine's
  /// `Flutter.framework.dSYM`, and one per native asset framework. Debug
  /// builds have none, so they only remove stale ones.
  Future<void> _publishDebugSymbols({
    required String appFramework,
    required String engineSlice,
    required List<String> nativeAssetFrameworks,
  }) async {
    final paths = runtime.host.paths.context;
    final fs = runtime.host.fileSystem;
    final wanted = <String, String>{
      if (options.buildMode.isPrecompiled)
        for (final dsym in [
          '$appFramework.dSYM',
          paths.join(engineSlice, 'dSYMs', 'Flutter.framework.dSYM'),
          for (final framework in nativeAssetFrameworks) '$framework.dSYM',
        ])
          if (fs.directory(dsym).existsSync()) paths.basename(dsym): dsym,
    };
    final output = fs.directory(outputDirectory);
    await for (final entity in output.list(followLinks: false)) {
      final name = paths.basename(entity.path);
      if (name.endsWith('.framework.dSYM') && !wanted.containsKey(name)) {
        await entity.delete(recursive: true);
        await _deleteIfExists(fs.file(_dsymStamp(name)));
      }
    }
    for (final MapEntry(key: name, value: source) in wanted.entries) {
      final dest = fs.directory(paths.join(outputDirectory, name));
      final stamp = fs.file(_dsymStamp(name));
      final signature = await _treeSignature(source);
      if (dest.existsSync() &&
          stamp.existsSync() &&
          await stamp.readAsString() == signature) {
        continue;
      }
      if (dest.existsSync()) await dest.delete(recursive: true);
      await runtime.directoryCopier.copy(source, dest.path);
      await stamp.writeAsString(signature);
    }
  }

  String _dsymStamp(String name) =>
      runtime.host.paths.context.join(outputDirectory, '.$name.stamp');

  static Future<void> _deleteIfExists(File file) async {
    if (file.existsSync()) await file.delete();
  }

  /// Cheap change detector for a dSYM: its source path plus every file's
  /// relative path, size, and mtime (no content reads).
  Future<String> _treeSignature(String root) async {
    final paths = runtime.host.paths.context;
    final lines = <String>[root];
    await for (final entity
        in runtime.host.fileSystem.directory(root).list(recursive: true)) {
      if (entity is! File) continue;
      final stat = entity.statSync();
      lines.add(
        '${paths.relative(entity.path, from: root)}\t${stat.size}\t'
        '${stat.modified.microsecondsSinceEpoch}',
      );
    }
    lines.sort();
    return lines.join('\n');
  }

  static List<int> _binaryInfoPlist(String xml) {
    final plist = InfoPlistPipeline.parse(xml);
    return BinaryPlist.writeInfo(SplayTreeMap<String, Object?>.from(plist));
  }

  /// Generate and write `Info.plist` into [bundleDir] through the shared
  /// [InfoPlistPipeline]: `$(VAR)` substitution, mandatory iOS keys,
  /// compiled app icon and launch screen, storyboard stripping, the scene
  /// manifest and ObjC class name normalization.
  Future<String> _writeInfoPlist(
    String bundleDir, {
    required IosDeploymentTarget deploymentTarget,
    required String sdkName,
    required String? sdkPath,
    required RunnerBinary runner,
    required StagedIosResources resources,
    required List<SwiftPmBundleResource> podResources,
    required BuildWarnings warnings,
  }) async {
    final fileSystem = runtime.host.fileSystem;
    final paths = runtime.host.paths.context;
    final substitutions = await buildSubstitutionMap(sdkName: sdkName);
    if (runner.moduleName case final name?) {
      substitutions['PRODUCT_MODULE_NAME'] = name;
    }
    final pipeline = InfoPlistPipeline(fileSystem: fileSystem, paths: paths);
    final context = InfoPlistContext(
      bundleId: bundleId,
      minimumOsVersion: deploymentTarget.version,
      marketingVersion: _versions.shortVersion,
      bundleVersion: _versions.bundleVersion,
      forceMarketingVersion: options.buildName != null,
      forceBundleVersion: options.buildNumber != null,
      deviceFamilies: resources.deviceFamily,
      platformKeys: SdkPlistMetadata(
        sdkName: sdkName,
        build: sdkPath == null
            ? null
            : XcodeBuildMetadata.load(fileSystem, paths, sdkPath),
      ).keys(runtime.target.buildPlatform),
      normalizeObjCClassNames: runner.mainStoryboard == null,
      scene: runner.mainStoryboard != null
          ? null
          : ScenePolicy.insertRole(
              delegateClass: runner.sceneDelegateClass ?? 'SceneDelegate',
              configurationName: 'flutter',
            ),
      expand: (value) => expandBuildSettings(
        value,
        substitutions,
        onUnknown: _warnUnknownSetting,
      ),
    );
    final plist = pipeline.resolve(
      source: await this.context.loadPlistTemplate(resources.infoPlistPath),
      context: context,
      contributor: FlutterInfoPlistContributor(
        vmServiceDiscovery: options.buildMode != FlutterBuildMode.release,
        // Carry the app's own App Groups forward so the sign/install stage
        // can provision them alongside its extensions'.
        appGroups: _hostAppGroups(),
      ),
    );
    // Before storyboard stripping: a launch storyboard that cannot be
    // compiled is translated into `UILaunchScreen` here, and stripping then
    // only removes what could not be translated.
    final compiled = await _compileAppResources(
      plist,
      bundleDir: bundleDir,
      deploymentTarget: deploymentTarget,
      resources: resources,
      substitutions: substitutions,
    );
    if (runner.mainStoryboard case final main?) {
      final directory = paths.join(bundleDir, main.directory);
      await fileSystem.directory(directory).create(recursive: true);
      for (final file in main.compiled.files.entries) {
        await fileSystem
            .file(paths.join(directory, file.key))
            .writeAsBytes(file.value);
      }
    }
    await stagePodResources(
      AppleResourceStager(
        fileSystem: fileSystem,
        paths: paths,
        log: runtime.runner.log,
      ),
      bundleDir,
      podResources,
      deploymentTarget.version,
      collisionError: FlutterBuildError.new,
    );
    await PrivacyTrackingDomains.merge(
      plist,
      fileSystem: fileSystem,
      paths: paths,
      bundleDir: bundleDir,
    );
    final xml = await pipeline.write(
      pipeline.finish(
        plist,
        context: context,
        resources: compiled,
        bundleDir: bundleDir,
        onRemovedStoryboard: (key, name) => warnings.warn(
          'build.storyboard_skipped',
          subject: '$key:$name',
          message:
              'Removed $key="$name" because the storyboard is missing '
              'from the app bundle.',
          hint: 'Restore the storyboard or remove its Info.plist reference.',
        ),
      ),
      bundleDir,
    );
    return xml;
  }

  Future<AppResourceResult?> _compileAppResources(
    InfoPlistDict plist, {
    required String bundleDir,
    required IosDeploymentTarget deploymentTarget,
    required StagedIosResources resources,
    required Map<String, String> substitutions,
  }) {
    final paths = runtime.host.paths.context;
    final appIconName = resources.appIconName == null
        ? null
        : expandBuildSettings(
            resources.appIconName!,
            substitutions,
            onUnknown: _warnUnknownSetting,
          );
    return AppleResourceStager(
      fileSystem: runtime.host.fileSystem,
      paths: paths,
      log: runtime.runner.log,
    ).compileXcodeResources(
      staged: resources,
      bundleDir: bundleDir,
      infoPlist: plist,
      deploymentTarget: deploymentTarget.version,
      moduleName: 'Runner',
      appIconName: appIconName,
      alternateAppIconNames: resources.alternateAppIconNames,
      includeAllAppIcons: resources.includeAllAppIcons,
      accentColorName: resources.accentColorName,
      carCacheDirectory: runtime.policy.buildDirectory(
        projectRoot,
        'xcross-asset-catalog',
      ),
      compileEmptyResourceResult: true,
    );
  }

  /// App Groups declared by the application target's entitlements file.
  List<String> _hostAppGroups() {
    final extensionGroups = runtime.extensions.applicationEntitlements(
      projectRoot,
    );
    return runtime.extensions.readAppGroups(extensionGroups);
  }

  void _warnUnknownSetting(String name) => runtime.runner.log.logWarn(
    'Info.plist references \$($name), which no build setting defines. '
    'It expands to an empty string.',
  );

  /// Build the `$(VAR)` substitution map.
  ///
  /// Precedence (lowest → highest):
  ///   1. Hard-coded defaults (`1.0.0` / `1`).
  ///   2. The selected project configuration's xcconfig and inline settings.
  ///   3. The selected target configuration's xcconfig and inline settings.
  ///      Without a referenced xcconfig, fall back to Flutter's configuration.
  ///   4. Resolved bundle versions (CLI flags > `pubspec.yaml` > xcconfig >
  ///      `project.pbxproj` > defaults), passed as xcconfig overrides so
  ///      derived xcconfig variables expand consistently.
  @visibleForTesting
  Future<Map<String, String>> buildSubstitutionMap({String? sdkName}) async {
    final selectedSdk = sdkName ?? runtime.target.buildPlatform.sdkName;
    final subs = <String, String>{
      'EXECUTABLE_NAME': PlistDefaults.executable,
      'PRODUCT_NAME': PlistDefaults.executable,
      'PRODUCT_MODULE_NAME': PlistDefaults.executable,
      'PRODUCT_BUNDLE_IDENTIFIER': bundleId,
      'DEVELOPMENT_LANGUAGE': 'en',
      'FLUTTER_BUILD_NAME': _versions.shortVersion,
      'FLUTTER_BUILD_NUMBER': _versions.bundleVersion,
      // Xcode expands these from the application target's build settings.
      // Without them, `ios/Runner/Info.plist` (which references them by
      // default) ships a literal "$(MARKETING_VERSION)" as the app version.
      'MARKETING_VERSION': _versions.shortVersion,
      'CURRENT_PROJECT_VERSION': _versions.bundleVersion,
    };

    // `receive_sharing_intent` and friends point the app's `AppGroupId` key
    // at `$(CUSTOM_GROUP_ID)`, which Xcode expands from the target's build
    // settings. The extension build already substitutes it; doing the same
    // here keeps both sides naming one container, instead of the app reading
    // back the literal `$(CUSTOM_GROUP_ID)` and finding nothing shared.
    final hostGroups = _hostAppGroups();
    if (hostGroups.isNotEmpty) {
      subs['CUSTOM_GROUP_ID'] = hostGroups.first;
    }

    final overrides = _buildVersionOverrides();
    final baseConfiguration = xcodeBaseConfiguration(options.buildMode);

    final pbxproj = runtime.projects.findPbxproj(projectRoot);
    final project = pbxproj == null
        ? null
        : runtime.projects.parseFile(pbxproj);
    final configuration =
        project?.configurationName(baseConfiguration, options.flavor) ??
        baseConfiguration;
    final target = project?.applicationTarget;

    final layers = project == null || target == null
        ? const <
            ({String? name, String? xcconfig, Map<String, Object?> settings})
          >[]
        : project.configurationLayers(
            target,
            preferredConfiguration: configuration,
            paths: runtime.host.paths.context,
          );

    final effectiveConfiguration = layers.isEmpty
        ? configuration
        : layers.last.name ?? layers.first.name ?? configuration;

    if (project != null && target != null) {
      subs.addAll({
        'CONFIGURATION': effectiveConfiguration,
        'SRCROOT': project.projectDirectory,
        'PROJECT_DIR': project.projectDirectory,
        'PLATFORM_NAME': selectedSdk,
        'TARGET_NAME': ?target.string('name'),
      });
    }

    Future<void> readConfigurationFiles(Iterable<String> files) async {
      subs.addAll(
        await runtime.xcconfigs.readFiles(
          files,
          configuration: effectiveConfiguration,
          sdk: selectedSdk,
          defaults: subs,
          overrides: overrides,
        ),
      );
    }

    if (!layers.any((layer) => layer.xcconfig != null)) {
      await readConfigurationFiles(_fallbackXcconfigPaths(baseConfiguration));
    }

    for (final layer in layers) {
      if (layer.xcconfig case final path?) {
        await readConfigurationFiles([path]);
      }

      final inline = XcconfigEvaluation(
        configuration: effectiveConfiguration,
        sdk: selectedSdk,
        arch: 'arm64',
        defaults: subs,
        overrides: overrides,
        bindEagerly: false,
        strict: false,
      );

      for (final MapEntry(:key, :value) in layer.settings.entries) {
        if (value is! String) continue;
        try {
          inline.apply('$key = $value');
        } on FormatException {
          // Ignore unsupported inline assignments, as the Runner
          // build-setting evaluator does.
          continue;
        }
      }

      subs.addAll(inline.assigned());
    }

    subs.addAll(overrides);

    return subs;
  }

  List<String> _fallbackXcconfigPaths(String baseConfiguration) {
    final paths = runtime.host.paths.context;
    final directory = paths.join(projectRoot, 'ios', 'Flutter');
    final candidates = [
      paths.join(directory, '$baseConfiguration.xcconfig'),
      if (baseConfiguration == 'Profile')
        paths.join(directory, 'Release.xcconfig'),
      paths.join(directory, 'Generated.xcconfig'),
    ];
    for (final candidate in candidates) {
      if (runtime.host.fileSystem.file(candidate).existsSync()) {
        return [candidate];
      }
    }
    return const [];
  }

  /// Resolved bundle version settings passed as xcconfig overrides so both
  /// Flutter's variables, Xcode's equivalent settings, and any derived
  /// xcconfig variables expand with the winning version source.
  Map<String, String> _buildVersionOverrides() => {
    'FLUTTER_BUILD_NAME': _versions.shortVersion,
    'FLUTTER_BUILD_NUMBER': _versions.bundleVersion,
    'MARKETING_VERSION': _versions.shortVersion,
    'CURRENT_PROJECT_VERSION': _versions.bundleVersion,
  };
}

/// Flutter's Info.plist contribution: the Debug VM Service discovery keys
/// and the app's App Groups hand-off key.
@internal
final class FlutterInfoPlistContributor extends InfoPlistContributor {
  const FlutterInfoPlistContributor({
    required this.vmServiceDiscovery,
    this.appGroups = const [],
  });

  final bool vmServiceDiscovery;
  final List<String> appGroups;

  @override
  InfoPlistDict extras(InfoPlistContext context) => {
    if (appGroups.isNotEmpty)
      AppExtensionEntitlements.appGroupsInfoKey: [...appGroups],
  };

  @override
  void merge(InfoPlistDict plist, InfoPlistContext context) {
    if (vmServiceDiscovery) VmServiceDiscovery.merge(plist);
  }
}
