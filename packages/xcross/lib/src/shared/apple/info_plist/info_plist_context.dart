// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// An Info.plist being built: string keys to plist values (String, int,
/// double, Float32, bool, DateTime, ByteData, List, nested dicts).
@internal
typedef InfoPlistDict = Map<String, Object?>;

/// Substitutes `$(VAR)` and `${VAR}` in one plist string, the way Xcode's
/// Info.plist preprocessing does. How unknown variables are treated (left
/// as text, or empty with a warning) is up to the expander.
@internal
typedef InfoPlistExpander = String Function(String value);

/// How the pipeline guarantees the `UIApplicationSceneManifest` an iOS 27
/// app needs (TN3187).
@internal
@immutable
final class ScenePolicy {
  /// Keeps the other session roles and replaces only
  /// `UIWindowSceneSessionRoleApplication` (Flutter's Runner shim).
  const ScenePolicy.insertRole({
    required this.delegateClass,
    required this.configurationName,
    this.storyboard,
  }) : mode = SceneManifestMode.insertRole;

  /// Replaces all of `UISceneConfigurations` with the application role
  /// (a generated runner that defines no other scene classes).
  const ScenePolicy.replaceConfigurations({
    required this.delegateClass,
    required this.configurationName,
  }) : storyboard = null,
       mode = SceneManifestMode.replaceConfigurations;

  final String delegateClass;
  final String configurationName;

  /// The storyboard UIKit creates the scene's window from, if any.
  final String? storyboard;
  final SceneManifestMode mode;
}

@internal
enum SceneManifestMode { insertRole, replaceConfigurations }

/// What Xcode knows about the app target whose Info.plist is built.
@internal
@immutable
final class InfoPlistContext {
  const InfoPlistContext({
    required this.bundleId,
    required this.minimumOsVersion,
    required this.expand,
    this.executableName = 'Runner',
    this.productName = 'Runner',
    this.marketingVersion = '1.0',
    this.bundleVersion = '1',
    this.forceMarketingVersion = false,
    this.forceBundleVersion = false,
    this.deviceFamilies,
    this.platformKeys = const {},
    this.scene,
    this.developmentRegion = 'en',
    this.requireArm64DeviceCapability = true,
    this.normalizeObjCClassNames = true,
  });

  final String bundleId;
  final String executableName;

  /// `PRODUCT_NAME`, the `CFBundleName` default.
  final String productName;

  /// `CFBundleShortVersionString` when the plist has none or
  /// [forceMarketingVersion] (an explicit `--build-name`).
  final String marketingVersion;

  /// `CFBundleVersion` when the plist has none or [forceBundleVersion].
  final String bundleVersion;
  final bool forceMarketingVersion;
  final bool forceBundleVersion;

  /// `MinimumOSVersion` (the deployment target), always written.
  final String minimumOsVersion;

  /// `TARGETED_DEVICE_FAMILY`; when set it overwrites `UIDeviceFamily`
  /// like Xcode, otherwise a missing key becomes iPhone only.
  final List<int>? deviceFamilies;

  /// `CFBundleSupportedPlatforms` and the DT* keys, always written.
  final Map<String, Object?> platformKeys;

  /// Null leaves the scene manifest as the plist declares it.
  final ScenePolicy? scene;

  final String developmentRegion;

  /// Whether step 7 defaults `UIRequiredDeviceCapabilities` to `['arm64']`.
  final bool requireArm64DeviceCapability;

  /// Whether step 12 strips module prefixes from `UISceneDelegateClassName`
  /// and `NSPrincipalClass`.
  final bool normalizeObjCClassNames;

  final InfoPlistExpander expand;
}
