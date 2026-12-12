// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:apple_developer_kit/shared/appstoreconnect/asc_capabilities.dart';
import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/shared/signing/adhoc_signer.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/apple/entitlements/entitlements_resolver.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/artifact/app_capabilities.dart';
import 'package:xcross/src/shared/artifact/app_entitlements.dart';
import 'package:xcross/src/shared/artifact/embedded_extension.dart';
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

/// Resolved entitlement dictionary and derived `Info.plist` hand-off metadata.
@internal
final class SwiftResolvedEntitlements {
  const SwiftResolvedEntitlements({
    required this.entitlements,
    required this.plistMetadata,
    required this.appGroups,
  });

  static const empty = SwiftResolvedEntitlements(
    entitlements: {},
    plistMetadata: {},
    appGroups: [],
  );

  final Map<String, Object?> entitlements;
  final Map<String, Object?> plistMetadata;
  final List<String> appGroups;
}

/// Shared `.app` bundle embedding, entitlements metadata synthesis, Swift
/// back-deploy library staging, Mach-O alignment, and target post-sign helper.
@internal
final class SwiftBundleAssembler<T extends PlatformHostInterface> {
  const SwiftBundleAssembler({
    required this.target,
    required this.resources,
    required this.log,
  });

  static const _machoMagic64 = 0xFEEDFACF;
  static const _cpuTypeArm64 = 0x0100000C;

  final SwiftAppTarget<T> target;
  final SwiftBundleResources resources;
  final Log log;

  /// Resolves entitlements using [EntitlementsResolver] and returns the
  /// expanded entitlement dictionary, App Groups, and `Info.plist` hand-off
  /// entries (`XCrossEntitlements`, `XCrossCapabilities`, and
  /// `XCrossAppGroups`) when [target.embedsEntitlements] is true.
  SwiftResolvedEntitlements resolveEntitlements({
    required String projectRoot,
    required String appName,
    PbxProject? project,
    PbxObject? pbxTarget,
    String configuration = 'Debug',
    SettingExpander? expand,
    String? explicitEntitlementsPath,
    String? declaredSetting,
    List<String> searchFirst = const [],
    bool allowSearchFallback = true,
    Map<String, String> variables = const {},
    String subject = 'the app',
  }) {
    if (!target.embedsEntitlements) return SwiftResolvedEntitlements.empty;
    final fs = target.host.fileSystem;
    final paths = target.host.paths.context;
    final resolver = EntitlementsResolver(fs, paths: paths, warn: log.logWarn);

    Map<String, Object?>? rawEntitlements;
    if (explicitEntitlementsPath != null &&
        explicitEntitlementsPath.isNotEmpty) {
      rawEntitlements = resolver.read(
        explicitEntitlementsPath,
        subject: subject,
      );
    } else if (declaredSetting != null &&
        declaredSetting.trim().isNotEmpty &&
        project != null) {
      final path = resolver.declaredPath(
        project,
        declaredSetting.trim(),
        expand: expand ?? (value) => value,
        subject: subject,
      );
      if (path != null) {
        rawEntitlements = resolver.read(path, subject: subject);
      }
    } else if (allowSearchFallback) {
      rawEntitlements = resolver
          .resolve(
            project: project,
            target: pbxTarget,
            configuration: configuration,
            expand: expand,
            root: projectRoot,
            appName: appName,
            searchFirst: searchFirst,
            subject: subject,
          )
          ?.entitlements;
    }

    if (rawEntitlements == null || rawEntitlements.isEmpty) {
      return SwiftResolvedEntitlements.empty;
    }

    final expanded = <String, Object?>{};
    final dropped = <String>[];
    for (final entry in rawEntitlements.entries) {
      final value = _expandEntitlementValue(entry.value, variables);
      if (value == null) {
        dropped.add(entry.key);
      } else {
        expanded[entry.key] = value;
      }
    }
    if (dropped.isNotEmpty) {
      log.logTrace(
        'Omitting team-scoped entitlement values of $subject '
        '(require signing team): ${dropped.join(', ')}',
      );
    }
    if (expanded.isEmpty) return SwiftResolvedEntitlements.empty;

    final rawGroups = expanded['com.apple.security.application-groups'];
    final appGroups = <String>[
      if (rawGroups is List)
        for (final group in rawGroups)
          if (group is String &&
              group.trim().isNotEmpty &&
              !group.contains(r'$'))
            group.trim(),
    ];
    final capabilities = AscCapabilities.forEntitlements(expanded);
    final metadata = <String, Object?>{
      if (capabilities.isNotEmpty) AppCapabilities.infoPlistKey: capabilities,
      AppEntitlements.infoPlistKey: expanded,
      if (appGroups.isNotEmpty)
        AppExtensionEntitlements.appGroupsInfoKey: appGroups,
    };
    return SwiftResolvedEntitlements(
      entitlements: expanded,
      plistMetadata: metadata,
      appGroups: appGroups,
    );
  }

  /// Resolves entitlements using [EntitlementsResolver] and returns extra
  /// `Info.plist` entries (`XCrossEntitlements`, `XCrossCapabilities`, and
  /// `XCrossAppGroups`) when [target.embedsEntitlements] is true.
  Map<String, Object?> resolveEntitlementsPlistMetadata({
    required String projectRoot,
    required String appName,
    PbxProject? project,
    PbxObject? pbxTarget,
    String configuration = 'Debug',
    SettingExpander? expand,
    String? explicitEntitlementsPath,
    String? declaredSetting,
    List<String> searchFirst = const [],
    bool allowSearchFallback = true,
    Map<String, String> variables = const {},
    String subject = 'the app',
  }) => resolveEntitlements(
    projectRoot: projectRoot,
    appName: appName,
    project: project,
    pbxTarget: pbxTarget,
    configuration: configuration,
    expand: expand,
    explicitEntitlementsPath: explicitEntitlementsPath,
    declaredSetting: declaredSetting,
    searchFirst: searchFirst,
    allowSearchFallback: allowSearchFallback,
    variables: variables,
    subject: subject,
  ).plistMetadata;

  static Object? _expandEntitlementValue(
    Object? value,
    Map<String, String> variables,
  ) {
    if (value is String) {
      final expanded = variables.isEmpty
          ? value
          : expandBuildSettings(value, variables, preserveUnknown: true);
      if (expanded.contains(r'$(') || expanded.contains(r'${')) {
        return null;
      }
      return expanded;
    }
    if (value is List) {
      final kept = <Object?>[
        for (final element in value)
          if (_expandEntitlementValue(element, variables)
              case final Object item)
            item,
      ];
      return kept.isEmpty && value.isNotEmpty ? null : kept;
    }
    if (value is Map) {
      return <String, Object?>{
        for (final entry in value.entries)
          if (entry.key is String)
            if (_expandEntitlementValue(entry.value, variables)
                case final Object item)
              entry.key as String: item,
      };
    }
    return value;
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
  ///
  /// When [frameworksAppPath] is specified (such as when embedding an extension
  /// inside `<App>.app/PlugIns/<Ext>.appex`), dynamic frameworks and static
  /// framework stubs are placed in `<frameworksAppPath>/Frameworks` so
  /// `@executable_path/../../Frameworks` resolves them without duplicating host
  /// app frameworks, while [result.resourceBundles] land inside [appPath].
  Future<void> embedSwiftPmExecutableResult(
    SwiftPmExecutableResult result, {
    required String appPath,
    required String moduleName,
    required String minimumOsVersion,
    required String sdkVersion,
    String? frameworksAppPath,
    String? carCacheDirectory,
  }) => _embedSwiftPmArtifacts(
    appPath: appPath,
    frameworksAppPath: frameworksAppPath,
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
    String? frameworksAppPath,
    String? carCacheDirectory,
  }) async {
    final fs = target.host.fileSystem;
    final paths = target.host.paths.context;
    final copier = RecursiveDirectoryCopier(fileSystem: fs, paths: paths);
    final embedder = SwiftPmProductEmbedder(fs, paths, copier: copier);
    final frameworksDir = paths.join(
      frameworksAppPath ?? appPath,
      'Frameworks',
    );

    final productsToEmbed = frameworksAppPath == null
        ? dynamicProducts
        : [
            for (final product in dynamicProducts)
              if (!fs
                  .directory(paths.join(frameworksDir, product.frameworkName))
                  .existsSync())
                product,
          ];
    if (productsToEmbed.isNotEmpty) {
      fs.directory(frameworksDir).createSync(recursive: true);
      await embedder.copyPluginLibraries(
        productsToEmbed,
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

    if (libraryPaths.isNotEmpty) {
      await StaticFrameworkStubs(
        fileSystem: fs,
        paths: paths,
        copier: copier,
      ).embedLinked(
        libraryPaths,
        frameworksDir,
        simulator: !target.requiresArm64DeviceCapability,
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
  /// [appPath], embeds ad-hoc entitlements when [target.embedsEntitlements],
  /// and runs [target.postAssembleSign].
  Future<void> finalizeAppBundle({
    required String appPath,
    required String executableName,
    required String bundleId,
    required String sdkPath,
    Map<String, Map<String, Object?>> bundleEntitlements = const {},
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
    if (target.embedsEntitlements && bundleEntitlements.isNotEmpty) {
      await _embedAdHocEntitlements(bundleEntitlements, appPath: appPath);
    }
    await target.postAssembleSign(appPath, bundleId: bundleId, log: log);
  }

  Future<void> _embedAdHocEntitlements(
    Map<String, Map<String, Object?>> bundleEntitlements, {
    required String appPath,
  }) async {
    final fs = target.host.fileSystem;
    final paths = target.host.paths.context;
    final entries = bundleEntitlements.entries.toList()
      ..sort((a, b) {
        final aIsApp = paths.equals(a.key, appPath) ? 1 : 0;
        final bIsApp = paths.equals(b.key, appPath) ? 1 : 0;
        if (aIsApp != bIsApp) return aIsApp.compareTo(bIsApp);
        return a.key.compareTo(b.key);
      });

    for (final entry in entries) {
      final entitlements = entry.value;
      if (entitlements.isEmpty) continue;
      final bundleDir = entry.key;
      final plistFile = fs.file(paths.join(bundleDir, 'Info.plist'));
      if (!plistFile.existsSync()) continue;
      final infoBytes = await plistFile.readAsBytes();
      final Object decoded;
      try {
        decoded = SwiftBuildHelpers.parsePlistBytes(infoBytes);
      } on Object {
        continue;
      }
      if (decoded is! Map) continue;
      final execName = decoded['CFBundleExecutable'];
      final identifier = decoded['CFBundleIdentifier'];
      if (execName is! String ||
          execName.isEmpty ||
          identifier is! String ||
          identifier.isEmpty) {
        continue;
      }
      final binPath = paths.join(bundleDir, execName);
      final binFile = fs.file(binPath);
      if (!binFile.existsSync()) continue;
      final bytes = await binFile.readAsBytes();
      if (!_isThinArm64MachO(bytes)) continue;
      try {
        final signed = AdHocSigner.sign(
          bytes,
          path: binPath,
          identifier: identifier,
          entitlements: entitlements,
          infoPlist: infoBytes,
        );
        await binFile.writeAsBytes(signed, flush: true);
        fs.makeExecutable(binPath);
      } on AppleError catch (error) {
        log.logWarn(
          'Could not embed entitlements in $binPath: ${error.message}. '
          'External re-signers may not see embedded entitlements.',
        );
      }
    }
  }

  static bool _isThinArm64MachO(Uint8List bytes) {
    if (bytes.length < 32) return false;
    final data = ByteData.sublistView(bytes);
    return data.getUint32(0, Endian.little) == _machoMagic64 &&
        data.getUint32(4, Endian.little) == _cpuTypeArm64;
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
