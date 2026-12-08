// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/shared/ios_build_platform.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/apple/platform/sdk_plist_metadata.dart';
import 'package:xcross/src/shared/compose/compose_ios_constants.dart';
import 'package:xcross/src/shared/compose/project/ios_app_config.dart';
import 'package:xcross/src/shared/compose/project/kmp_project.dart';
import 'package:xcross/src/shared/errors/errors.dart';

/// [xml] (the `Info.plist` of an embedded framework or resource bundle)
/// with the platform keys the Compose app's own plist carries
/// (`CFBundleSupportedPlatforms`, `DTPlatformName`, `DTSDKName`,
/// `DTPlatformVersion`), so every bundle in the app names the same platform.
@internal
String composePlatformPlist(
  String xml,
  IosBuildPlatformInterface target, [
  SdkPlistMetadata sdk = const SdkPlistMetadata(),
]) {
  final parsed = PropertyListSerialization.propertyListWithString(xml);
  if (parsed is! Map) {
    throw const FormatException('Info.plist has no root dict');
  }
  return PropertyListSerialization.stringWithPropertyList({
    ...parsed.cast<String, Object?>(),
    ...composePlatformKeys(target, sdk),
  });
}

/// The platform and SDK provenance keys of a Compose bundle's `Info.plist`
/// for [target], from the real [sdk] metadata when known.
@internal
Map<String, Object?> composePlatformKeys(
  IosBuildPlatformInterface target, [
  SdkPlistMetadata sdk = const SdkPlistMetadata(),
]) => sdk.keys(target);

/// Scene delegate class the generated ObjC runner defines.
@internal
const composeSceneDelegateClassName = 'XcrossSceneDelegate';

/// Scene configuration name the generated runner declares.
@internal
const composeSceneConfigurationName = 'Default Configuration';

/// `UIApplicationSceneManifest` for a generated ObjC runner bundle, merged
/// over the [existing] value from the user's partial plist.
///
/// iOS 27 traps apps that do not adopt the UIKit scene lifecycle (TN3187),
/// and scenes only activate when Info.plist declares this manifest. Scenes
/// exist since iOS 13, so iOS 15..26 behave the same with it.
///
/// `UISceneConfigurations` is always replaced by the single application
/// role: the runner binary holds only Kotlin and the generated runner, so
/// any user role (the Swift host's application role, CarPlay, external
/// display) naming `$(PRODUCT_MODULE_NAME).SceneDelegate`, a custom scene
/// class or a storyboard would fail when UIKit connects it. A role without
/// a configuration falls back to the runner's delegate, which returns the
/// session's own configuration for non-application roles.
///
/// A boolean `UIApplicationSupportsMultipleScenes` is kept (iPad multiwindow
/// gets one Compose root per scene) and other manifest keys are kept. A
/// malformed (non-dict) manifest is replaced.
@internal
Map<String, Object?> composeSceneManifest(Object? existing) {
  final manifest = existing is Map
      ? existing.cast<String, Object?>()
      : const <String, Object?>{};
  final multiple = manifest['UIApplicationSupportsMultipleScenes'];
  return {
    ...manifest,
    'UIApplicationSupportsMultipleScenes': multiple is bool && multiple,
    'UISceneConfigurations': <String, Object?>{
      'UIWindowSceneSessionRoleApplication': [
        <String, Object?>{
          'UISceneClassName': 'UIWindowScene',
          'UISceneConfigurationName': composeSceneConfigurationName,
          'UISceneDelegateClassName': composeSceneDelegateClassName,
        },
      ],
    },
  };
}

@internal
final class ComposeInfoPlist {
  const ComposeInfoPlist(this.files, this.log);
  final HostFileSystemInterface files;
  final Log log;
  String build({
    required KmpProject project,
    required IosBuildPlatformInterface target,
    Map<String, Object?> extras = const {},
    String minimumOsVersion = composeMinimumIosVersion,
    SdkPlistMetadata sdk = const SdkPlistMetadata(),
  }) {
    final merged = <String, Object?>{..._composeDefaults};
    final runnable = project.entryKind == KmpEntryKind.runnableApp;
    var partial = _readPartial(project);
    if (partial != null && runnable) partial = _withoutHostKeys(partial);
    if (partial != null) {
      merged.addAll(
        _expandMap(_safeMap(partial, 'partial plist'), _buildSettings(project)),
      );
    }
    merged.addAll(_safeMap(extras, 'extras'));
    if (runnable) {
      merged['UIApplicationSceneManifest'] = composeSceneManifest(
        merged['UIApplicationSceneManifest'],
      );
    }
    merged.addAll(_required(project, target, minimumOsVersion, sdk));
    _addDefaultLaunchScreen(merged);
    return PropertyListSerialization.stringWithPropertyList(merged);
  }

  /// Keys of a Swift host's Info.plist that name storyboards, nibs or
  /// classes the generated runner bundle does not contain.
  ///
  /// `UIApplicationMain` loads `UIMainStoryboardFile` / `NSMainNibFile`
  /// before any scene connects and raises when the file is missing, and a
  /// runnable app bundle compiles no storyboards. The user's scene roles are
  /// dropped here, before `$(VAR)` expansion, so a discarded
  /// `$(PRODUCT_MODULE_NAME).SceneDelegate` does not warn.
  static const _hostOnlyKeys = {
    'UIMainStoryboardFile',
    'UIMainStoryboardFile~ipad',
    'UIMainStoryboardFile~iphone',
    'NSMainNibFile',
    'NSMainNibFile~ipad',
    'NSMainNibFile~iphone',
  };

  Map<String, Object?> _withoutHostKeys(Map<String, Object?> partial) {
    final result = <String, Object?>{};
    for (final MapEntry(:key, :value) in partial.entries) {
      if (_hostOnlyKeys.contains(key)) {
        log.logWarn(
          'Dropping $key from Info.plist: the Compose runner has no '
          'storyboard or nib to load.',
        );
      } else if (key == 'UIApplicationSceneManifest' && value is Map) {
        result[key] = {
          for (final MapEntry(:key, :value) in value.entries)
            if (key != 'UISceneConfigurations') key: value,
        };
      } else {
        result[key] = value;
      }
    }
    return result;
  }

  /// Defaults a Compose app needs but Xcode templates normally supply.
  ///
  /// Compose UI runs `PlistSanityCheck` on startup and *throws* (SIGABRT
  /// inside `terminateWithUnhandledException`, confirmed on device) when
  /// `CADisableMinimumFrameDurationOnPhone` is missing, because without it
  /// iOS caps the app at 60Hz on ProMotion displays. Xcode projects get the
  /// key from the template's Info.plist, so a generated bundle must add it
  /// or every Compose app crashes to a black screen at launch.
  ///
  /// These are defaults, not overrides: the project's own partial plist and
  /// explicit extras are merged on top.
  static const _composeDefaults = <String, Object?>{
    'CADisableMinimumFrameDurationOnPhone': true,
  };

  Map<String, Object?> _required(
    KmpProject project,
    IosBuildPlatformInterface target,
    String minimumOsVersion,
    SdkPlistMetadata sdk,
  ) {
    final config = project.iosConfig;
    final appName = project.appName;
    final bundleId = project.bundleId;
    return {
      'CFBundleExecutable': 'Runner',
      'CFBundleIdentifier': bundleId,
      'CFBundleName': appName,
      'CFBundleDisplayName': appName,
      'CFBundleShortVersionString': config?.marketingVersion ?? '1.0',
      'CFBundleVersion': config?.currentProjectVersion ?? '1',
      'CFBundlePackageType': 'APPL',
      'LSRequiresIPhoneOS': true,
      'MinimumOSVersion': minimumOsVersion,
      'UIRequiredDeviceCapabilities': ['arm64'],
      'UIDeviceFamily': deviceFamilyOf(config?.buildSettings),
      ...composePlatformKeys(target, sdk),
    };
  }

  /// An empty `UILaunchScreen` (the system background) when [plist] declares
  /// no launch screen, as an Xcode template would supply.
  ///
  /// Only a default: the project's own `UILaunchScreen` (`UIColorName`,
  /// `UIImageName` resolved from the compiled `Assets.car`) is kept as is,
  /// like Xcode keeps it. Forcing an empty dict replaced it and every IPA
  /// showed a plain white launch screen. A `UILaunchStoryboardName` also
  /// counts as declared, the assembler swaps an uncompiled one for a
  /// default `UILaunchScreen` itself.
  static void _addDefaultLaunchScreen(Map<String, Object?> plist) {
    final declared = plist.keys.any(
      (key) =>
          key == 'UILaunchScreen' ||
          key.startsWith('UILaunchScreen~') ||
          key == 'UILaunchStoryboardName' ||
          key.startsWith('UILaunchStoryboardName~'),
    );
    if (!declared) plist['UILaunchScreen'] = <String, Object?>{};
  }

  /// `TARGETED_DEVICE_FAMILY` (`"1,2"`) as Xcode writes it into
  /// `UIDeviceFamily`, iPhone only when unset.
  static List<int> deviceFamilyOf(Map<String, String>? settings) {
    final families = (settings?['TARGETED_DEVICE_FAMILY'] ?? '')
        .split(',')
        .map((v) => int.tryParse(v.trim()))
        .nonNulls
        .where((f) => f == 1 || f == 2)
        .toSet()
        .toList();
    return families.isEmpty ? const [1] : families;
  }

  /// What Xcode would substitute for `$(VAR)` in this app's Info.plist: the
  /// xcconfig's settings plus the identity this build actually uses.
  Map<String, String> _buildSettings(KmpProject project) {
    final config = project.iosConfig;
    return {
      'PRODUCT_BUNDLE_PACKAGE_TYPE': 'APPL',
      ...?config?.buildSettings,
      'PRODUCT_BUNDLE_IDENTIFIER': project.bundleId,
      'PRODUCT_NAME': project.appName,
      'PRODUCT_MODULE_NAME': 'Runner',
      'EXECUTABLE_NAME': 'Runner',
      'DEVELOPMENT_LANGUAGE': 'en',
      'MARKETING_VERSION': config?.marketingVersion ?? '1.0',
      'CURRENT_PROJECT_VERSION': config?.currentProjectVersion ?? '1',
    };
  }

  /// Substitutes `$(VAR)` and `${VAR}` in every string, like Xcode's Info.plist
  /// preprocessing. An unknown setting expands to nothing, as in Xcode.
  ///
  /// Copying the file verbatim left an app that reads configuration from its
  /// Info.plist (an API base URL, an OAuth client id) with the literal text
  /// `$(API_BASE_URL)`, which such an app rightly refuses at launch.
  Map<String, Object?> _expandMap(
    Map<String, Object?> map,
    Map<String, String> settings,
  ) => {
    for (final entry in map.entries) entry.key: _expand(entry.value, settings),
  };

  Object? _expand(Object? value, Map<String, String> settings) {
    if (value is String) {
      return value.replaceAllMapped(
        RegExp(r'\$\(([A-Za-z0-9_]+)\)|\$\{([A-Za-z0-9_]+)\}'),
        (match) {
          final name = match.group(1) ?? match.group(2)!;
          final expanded = settings[name];
          if (expanded == null) {
            log.logWarn(
              'Info.plist references \$($name), which no build setting '
              'defines. It expands to an empty string.',
            );
          }
          return expanded ?? '';
        },
      );
    }
    if (value is List) {
      return value.map((item) => _expand(item, settings)).toList();
    }
    if (value is Map) {
      return <String, Object?>{
        for (final entry in value.entries)
          entry.key as String: _expand(entry.value, settings),
      };
    }
    return value;
  }

  Map<String, Object?>? _readPartial(KmpProject project) {
    final root = project.root;
    final appDir =
        project.iosAppDir ?? IosAppConfigLoader(files).directory(root);
    final candidates = [
      ?project.iosConfig?.infoPlistPath,
      if (appDir != null) ...[
        p.join(appDir, 'iosApp', 'Info.plist'),
        p.join(appDir, 'Info.plist'),
      ],
      p.join(root, 'iosApp', 'iosApp', 'Info.plist'),
      p.join(root, 'iosApp', 'Info.plist'),
    ];
    for (final path in candidates) {
      final file = files.file(path);
      if (!file.existsSync()) continue;
      final object = PropertyListSerialization.propertyListWithString(
        file.readAsStringSync(),
      );
      if (object is! Map) {
        throw XcrossError(
          'Compose Info.plist root must be a dictionary: $path',
        );
      }
      return object.cast<String, Object?>();
    }
    return null;
  }

  Map<String, Object?> _safeMap(Map<Object?, Object?> map, String source) {
    final result = <String, Object?>{};
    for (final entry in map.entries) {
      final key = entry.key;
      if (key is! String || key.isEmpty) {
        throw XcrossError('Unsafe $source key: $key');
      }
      result[key] = _safeValue(entry.value, '$source.$key');
    }
    return result;
  }

  Object? _safeValue(Object? value, String path) {
    if (value == null ||
        value is String ||
        value is int ||
        value is double ||
        value is bool) {
      return value;
    }
    if (value is Float32) return value;
    if (value is List) {
      return value
          .map((item) => _safeValue(item, path))
          .toList(growable: false);
    }
    if (value is Map) return _safeMap(value.cast<Object?, Object?>(), path);
    throw XcrossError('Unsafe plist value at $path: ${value.runtimeType}');
  }
}
