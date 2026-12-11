// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/shared/ios_build_platform.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_contributor.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_pipeline.dart';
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
Map<String, Object?> composeSceneManifest(Object? existing) =>
    InfoPlistPipeline.sceneManifest(
      existing,
      const ScenePolicy.replaceConfigurations(
        delegateClass: composeSceneDelegateClassName,
        configurationName: composeSceneConfigurationName,
      ),
    );

@internal
final class ComposeInfoPlist {
  const ComposeInfoPlist(this.files, this.log);
  final HostFileSystemInterface files;
  final Log log;

  /// The finished Info.plist dict, for a bundle without compiled resources.
  InfoPlistDict build({
    required KmpProject project,
    required IosBuildPlatformInterface target,
    Map<String, Object?> extras = const {},
    String minimumOsVersion = composeMinimumIosVersion,
    SdkPlistMetadata sdk = const SdkPlistMetadata(),
  }) {
    final context = this.context(
      project: project,
      target: target,
      minimumOsVersion: minimumOsVersion,
      sdk: sdk,
    );
    final pipeline = InfoPlistPipeline(fileSystem: files, paths: p.context);
    return pipeline.finish(
      resolve(project: project, context: context, extras: extras),
      context: context,
    );
  }

  /// What Xcode knows about the Compose app target.
  InfoPlistContext context({
    required KmpProject project,
    required IosBuildPlatformInterface target,
    String minimumOsVersion = composeMinimumIosVersion,
    SdkPlistMetadata sdk = const SdkPlistMetadata(),
  }) {
    final config = project.iosConfig;
    final settings = _buildSettings(project);
    final families = config?.buildSettings['TARGETED_DEVICE_FAMILY'];
    return InfoPlistContext(
      bundleId: project.bundleId,
      productName: project.appName,
      marketingVersion: config?.marketingVersion ?? '1.0',
      bundleVersion: config?.currentProjectVersion ?? '1',
      minimumOsVersion: minimumOsVersion,
      deviceFamilies: families == null
          ? null
          : deviceFamilyOf(config?.buildSettings),
      platformKeys: composePlatformKeys(target, sdk),
      scene: project.entryKind == KmpEntryKind.runnableApp
          ? const ScenePolicy.replaceConfigurations(
              delegateClass: composeSceneDelegateClassName,
              configurationName: composeSceneConfigurationName,
            )
          : null,
      expand: (value) => expandBuildSettings(
        value,
        settings,
        onUnknown: (name) => log.logWarn(
          'Info.plist references \$($name), which no build setting '
          'defines. It expands to an empty string.',
        ),
      ),
    );
  }

  /// Pipeline steps 1 to 7 for [project]: the plist before resources.
  InfoPlistDict resolve({
    required KmpProject project,
    required InfoPlistContext context,
    Map<String, Object?> extras = const {},
  }) => InfoPlistPipeline(fileSystem: files, paths: p.context).resolve(
    source: _readPartial(project),
    // A Compose app without an Info.plist declared no orientations before
    // the shared pipeline: keep that instead of Flutter's portrait-only
    // fallback (the empty UILaunchScreen still comes from step 10).
    fallback: const {},
    context: context,
    contributor: ComposeInfoPlistContributor(
      this,
      runnable: project.entryKind == KmpEntryKind.runnableApp,
      extrasMap: extras,
      forceProductName: project.appNameOverridden,
    ),
  );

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
}

/// Compose's Info.plist contribution: the frame-rate default and app name
/// under the project plist, host-only keys dropped, hand-off extras on top,
/// and `CFBundleName` / `CFBundleDisplayName` restored when blank or when
/// `--app-name` explicitly overrides them.
@internal
final class ComposeInfoPlistContributor extends InfoPlistContributor {
  const ComposeInfoPlistContributor(
    this.owner, {
    required this.runnable,
    required this.extrasMap,
    this.forceProductName = false,
  });

  final ComposeInfoPlist owner;
  final bool runnable;
  final Map<String, Object?> extrasMap;
  final bool forceProductName;

  @override
  InfoPlistDict defaults(InfoPlistContext context) => {
    ...ComposeInfoPlist._composeDefaults,
    'CFBundleName': context.productName,
    'CFBundleDisplayName': context.productName,
  };

  @override
  InfoPlistDict sanitizeSource(
    InfoPlistDict source,
    InfoPlistContext context,
  ) => runnable ? owner._withoutHostKeys(source) : source;

  @override
  InfoPlistDict extras(InfoPlistContext context) => extrasMap;

  @override
  void merge(InfoPlistDict plist, InfoPlistContext context) {
    if (forceProductName || _isBlank(plist['CFBundleName'])) {
      plist['CFBundleName'] = context.productName;
    }
    if (forceProductName || _isBlank(plist['CFBundleDisplayName'])) {
      plist['CFBundleDisplayName'] = context.productName;
    }
  }

  static bool _isBlank(Object? value) =>
      value is! String || value.trim().isEmpty;
}
