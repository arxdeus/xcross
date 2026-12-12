// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/apple/app_resource_compiler.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/apple/bundle/bundle_pkg_info.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_contributor.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_pipeline.dart';
import 'package:xcross/src/shared/apple/platform/sdk_plist_metadata.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

/// [InfoPlistContributor] supplying `xtool 2.0.0` and native Swift iOS app
/// defaults without hardcoding platform identities.
@internal
final class SwiftInfoPlistContributor extends InfoPlistContributor {
  const SwiftInfoPlistContributor({
    required this.requireArm64DeviceCapability,
    required this.deviceFamilies,
    this.hadExplicitRequiredCapabilities = false,
    this.includeDefaultLaunchScreen = false,
    this.iconFileName,
    this.displayName,
  });

  final bool requireArm64DeviceCapability;
  final List<int> deviceFamilies;
  final bool hadExplicitRequiredCapabilities;
  final bool includeDefaultLaunchScreen;
  final String? iconFileName;
  final String? displayName;

  @override
  InfoPlistDict defaults(InfoPlistContext context) => {
    'CFBundleDevelopmentRegion': context.developmentRegion,
    'CFBundleDisplayName': displayName ?? context.productName,
    'CFBundleExecutable': context.executableName,
    'CFBundleIdentifier': context.bundleId,
    'CFBundleInfoDictionaryVersion': '6.0',
    'CFBundleName': context.productName,
    'CFBundlePackageType': 'APPL',
    'CFBundleShortVersionString': context.marketingVersion,
    'CFBundleVersion': context.bundleVersion,
    'LSRequiresIPhoneOS': true,
    'UIDeviceFamily': deviceFamilies,
    if (includeDefaultLaunchScreen) 'UILaunchScreen': const <String, Object?>{},
    'UISupportedInterfaceOrientations': const [
      'UIInterfaceOrientationPortrait',
      'UIInterfaceOrientationLandscapeLeft',
      'UIInterfaceOrientationLandscapeRight',
    ],
    if (deviceFamilies.contains(2))
      'UISupportedInterfaceOrientations~ipad': const [
        'UIInterfaceOrientationPortrait',
        'UIInterfaceOrientationPortraitUpsideDown',
        'UIInterfaceOrientationLandscapeLeft',
        'UIInterfaceOrientationLandscapeRight',
      ],
  };

  @override
  void merge(InfoPlistDict plist, InfoPlistContext context) {
    if (iconFileName case final icon?) {
      plist.putIfAbsent('CFBundleIconFile', () => icon);
    }
    if (requireArm64DeviceCapability) {
      final raw = plist['UIRequiredDeviceCapabilities'];
      if (raw is List) {
        if (!raw.contains('arm64')) {
          plist['UIRequiredDeviceCapabilities'] = [...raw, 'arm64'];
        }
      } else if (raw == null) {
        plist['UIRequiredDeviceCapabilities'] = const ['arm64'];
      }
    } else if (!hadExplicitRequiredCapabilities) {
      plist.remove('UIRequiredDeviceCapabilities');
    }
  }
}

/// Pure-Dart Info.plist + PkgInfo synthesis, merging, expansion, and UTF-8 XML
/// plist emission for Swift/Xcode apps, extensions, and frameworks.
@internal
final class SwiftInfoPlist<T extends PlatformHostInterface> {
  const SwiftInfoPlist({
    required this.fileSystem,
    required this.paths,
    required this.target,
    required this.log,
  });

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final SwiftAppTarget<T> target;
  final Log log;

  /// Reads an XML or binary `.plist` file into a mutable [InfoPlistDict].
  InfoPlistDict? readPlistIfExists(String? path) {
    if (path == null || path.isEmpty) return null;
    final file = fileSystem.file(path);
    if (!file.existsSync()) {
      throw XcrossError('Info.plist file does not exist: $path');
    }
    final bytes = file.readAsBytesSync();
    if (bytes.isEmpty) return <String, Object?>{};
    final decoded = SwiftBuildHelpers.parsePlistBytes(bytes);
    if (decoded is! Map) {
      throw XcrossError('Expected dictionary in Info.plist at $path');
    }
    return {
      for (final entry in decoded.entries)
        if (entry.key is String) entry.key as String: entry.value,
    };
  }

  /// Synthesizes Xcode `INFOPLIST_KEY_*` entries from an evaluated build-setting
  /// map (supporting both `.pbxproj` and `.xcconfig` definitions).
  Map<String, Object?> synthesizeGeneratedKeys(Map<String, String> settings) {
    final result = <String, Object?>{};
    for (final entry in settings.entries) {
      const prefix = 'INFOPLIST_KEY_';
      if (!entry.key.startsWith(prefix)) continue;
      final key = entry.key.substring(prefix.length);
      if (key.isEmpty) continue;
      final value = entry.value.trim();
      switch (key) {
        case 'UISupportedInterfaceOrientations_iPhone' ||
            'UISupportedInterfaceOrientations':
          result['UISupportedInterfaceOrientations'] = value
              .split(RegExp(r'\s+'))
              .where((s) => s.isNotEmpty)
              .toList();
        case 'UISupportedInterfaceOrientations_iPad':
          result['UISupportedInterfaceOrientations~ipad'] = value
              .split(RegExp(r'\s+'))
              .where((s) => s.isNotEmpty)
              .toList();
        case 'UILaunchScreen_Generation':
          if (_isTruthy(value)) {
            result.putIfAbsent('UILaunchScreen', () => <String, Object?>{});
          }
        case 'UIApplicationSceneManifest_Generation':
          if (_isTruthy(value)) {
            result.putIfAbsent(
              'UIApplicationSceneManifest',
              () => <String, Object?>{
                'UIApplicationSupportsMultipleScenes': false,
              },
            );
          }
        default:
          result[key] = _parsePlistScalar(value);
      }
    }
    return result;
  }

  /// Builds and writes the main application's XML `Info.plist` and `PkgInfo`.
  Future<InfoPlistDict> writeAppInfoPlist({
    required String bundleDir,
    required String bundleId,
    required String executableName,
    required String productName,
    required String minimumOsVersion,
    required String sdkPath,
    required Map<String, String> buildSettings,
    Map<String, Object?>? sourcePlist,
    Map<String, Object?> generatedKeys = const {},
    Map<String, Object?> extraMetadata = const {},
    AppResourceResult? compiledResources,
    String marketingVersion = '1.0',
    String bundleVersion = '1',
    String developmentRegion = 'en',
    String? iconPath,
    bool includeDefaultLaunchScreen = false,
  }) async {
    fileSystem.directory(bundleDir).createSync(recursive: true);

    String? copiedIconName;
    if (iconPath != null && iconPath.isNotEmpty) {
      final iconFile = fileSystem.file(iconPath);
      if (!iconFile.existsSync()) {
        throw XcrossError(
          'Icon path declared in xtool.yml does not exist: $iconPath',
        );
      }
      copiedIconName = paths.basename(iconPath);
      await SwiftBuildHelpers.copyFileMaterialized(
        iconPath,
        paths.join(bundleDir, copiedIconName),
        fileSystem: fileSystem,
        paths: paths,
        log: log,
      );
    }

    final mergedSource = <String, Object?>{...generatedKeys, ...?sourcePlist};

    final platformKeys = _sdkPlatformKeys(sdkPath);
    final families = _parseDeviceFamilies(
      buildSettings['TARGETED_DEVICE_FAMILY'],
    );
    final contributor = SwiftInfoPlistContributor(
      requireArm64DeviceCapability: target.requiresArm64DeviceCapability,
      deviceFamilies: families,
      hadExplicitRequiredCapabilities: mergedSource.containsKey(
        'UIRequiredDeviceCapabilities',
      ),
      includeDefaultLaunchScreen: includeDefaultLaunchScreen,
      iconFileName: copiedIconName,
    );

    final context = InfoPlistContext(
      bundleId: bundleId,
      executableName: executableName,
      productName: productName,
      minimumOsVersion: minimumOsVersion,
      marketingVersion: marketingVersion,
      bundleVersion: bundleVersion,
      developmentRegion: developmentRegion,
      deviceFamilies: families,
      platformKeys: platformKeys,
      expand: (value) => expandBuildSettings(value, buildSettings),
    );

    final pipeline = InfoPlistPipeline(fileSystem: fileSystem, paths: paths);
    final resolved = pipeline.build(
      source: mergedSource,
      context: context,
      contributor: contributor,
      resources: compiledResources,
      bundleDir: bundleDir,
      onRemovedStoryboard: (key, name) {
        log.logWarn(
          'Removed uncompiled $key "$name" from Info.plist because no '
          '.storyboardc was produced for it.',
        );
      },
    );
    if (!target.requiresArm64DeviceCapability &&
        !mergedSource.containsKey('UIRequiredDeviceCapabilities')) {
      resolved.remove('UIRequiredDeviceCapabilities');
    }
    if (extraMetadata.isNotEmpty) {
      resolved.addAll(InfoPlistPipeline.safeMap(extraMetadata, 'Info.plist'));
    }

    await _writeXmlPlistAndPkgInfo(
      resolved,
      bundleDir: bundleDir,
      writePkgInfo: true,
    );
    return resolved;
  }

  /// Writes XML `Info.plist` for an auxiliary bundle (`.appex`, `.framework`,
  /// `.bundle`) preserving custom keys while expanding `$(VAR)` placeholders.
  Future<InfoPlistDict> writeAuxiliaryBundlePlist({
    required String bundleDir,
    required String packageType,
    required String bundleId,
    required String executableName,
    required String productName,
    required String minimumOsVersion,
    required String sdkPath,
    required Map<String, String> buildSettings,
    Map<String, Object?>? sourcePlist,
    Map<String, Object?> generatedKeys = const {},
    Map<String, Object?> extraMetadata = const {},
    String marketingVersion = '1.0',
    String bundleVersion = '1',
    String developmentRegion = 'en',
  }) async {
    fileSystem.directory(bundleDir).createSync(recursive: true);
    final platformKeys = _sdkPlatformKeys(sdkPath);

    final merged = <String, Object?>{
      'CFBundleDevelopmentRegion': developmentRegion,
      if (packageType == 'XPC!') 'CFBundleDisplayName': productName,
      'CFBundleExecutable': executableName,
      'CFBundleIdentifier': bundleId,
      'CFBundleInfoDictionaryVersion': '6.0',
      'CFBundleName': productName,
      'CFBundlePackageType': packageType,
      'CFBundleShortVersionString': marketingVersion,
      'CFBundleVersion': bundleVersion,
      'MinimumOSVersion': minimumOsVersion,
      'CFBundleSupportedPlatforms': [target.buildPlatform.platformName],
      ...platformKeys,
      ...generatedKeys,
      ...?sourcePlist,
    };

    final expandedRaw = _expandPlistValue(merged, buildSettings);
    final expanded = Map<String, Object?>.from(
      expandedRaw is Map ? expandedRaw : merged,
    );
    expanded['CFBundleIdentifier'] = bundleId;
    expanded['CFBundleExecutable'] = executableName;
    expanded['CFBundlePackageType'] = packageType;
    final displayName = expanded['CFBundleDisplayName'];
    if (packageType == 'XPC!' &&
        (displayName is! String || displayName.trim().isEmpty)) {
      expanded['CFBundleDisplayName'] = productName;
    }
    if (extraMetadata.isNotEmpty) {
      expanded.addAll(extraMetadata);
    }

    final sanitized = InfoPlistPipeline.safeMap(expanded, 'Info.plist');
    await _writeXmlPlistAndPkgInfo(
      sanitized,
      bundleDir: bundleDir,
      writePkgInfo: false,
    );
    return sanitized;
  }

  Map<String, Object?> _sdkPlatformKeys(String sdkPath) {
    if (sdkPath.isEmpty || !fileSystem.directory(sdkPath).existsSync()) {
      return const SdkPlistMetadata().keys(target.buildPlatform);
    }
    return SdkPlistMetadata.load(
      fileSystem,
      paths,
      sdkPath,
    ).keys(target.buildPlatform);
  }

  Future<void> _writeXmlPlistAndPkgInfo(
    InfoPlistDict plist, {
    required String bundleDir,
    required bool writePkgInfo,
  }) async {
    final xml = PropertyListSerialization.stringWithPropertyList(plist);
    await fileSystem
        .file(paths.join(bundleDir, 'Info.plist'))
        .writeAsString(xml, flush: true);

    if (writePkgInfo) {
      await fileSystem
          .file(paths.join(bundleDir, BundlePkgInfo.fileName))
          .writeAsString(BundlePkgInfo.contentsForDict(plist), flush: true);
    }
  }

  Object? _expandPlistValue(Object? value, Map<String, String> settings) {
    if (value is String) {
      return expandBuildSettings(value, settings);
    }
    if (value is List) {
      return [for (final item in value) _expandPlistValue(item, settings)];
    }
    if (value is Map) {
      return <String, Object?>{
        for (final entry in value.entries)
          if (entry.key is String)
            entry.key as String: _expandPlistValue(entry.value, settings),
      };
    }
    return value;
  }

  List<int> _parseDeviceFamilies(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const [1, 2];
    final ids = <int>[];
    for (final token in raw.split(RegExp(r'[\s,]+'))) {
      final parsed = int.tryParse(token.trim());
      if (parsed != null && !ids.contains(parsed)) {
        ids.add(parsed);
      }
    }
    return ids.isEmpty ? const [1, 2] : ids;
  }

  bool _isTruthy(String raw) {
    final normalized = raw.trim().toLowerCase();
    return normalized == 'yes' || normalized == 'true' || normalized == '1';
  }

  Object _parsePlistScalar(String raw) {
    final lower = raw.toLowerCase();
    if (lower == 'yes' || lower == 'true') return true;
    if (lower == 'no' || lower == 'false') return false;
    return raw;
  }

  /// Resolves `TARGETED_DEVICE_FAMILY` to `AssetIdiom` set for asset compilation.
  static Set<AssetIdiom> assetIdiomsFromSettings(String? raw) {
    final families = raw?.split(RegExp(r'[\s,]+')) ?? const ['1'];
    final idioms = <AssetIdiom>{};
    for (final family in families) {
      if (family.trim() == '1') idioms.add(AssetIdiom.iphone);
      if (family.trim() == '2') idioms.add(AssetIdiom.ipad);
    }
    return idioms.isEmpty ? const {AssetIdiom.iphone} : idioms;
  }
}
