// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// Base URL for Flutter engine and artifact downloads.
@internal
const String flutterArtifactBaseUrl =
    'https://storage.googleapis.com/flutter_infra_release/flutter';

/// DevFS and related Flutter-on-device constants.
@internal
abstract final class FlutterDeviceConstants {
  /// Name of the DevFS filesystem registered with the Dart VM.
  static const String devFsName = 'xcross';
}

/// Constants describing the iOS deployment target and SDK versions.
@internal
abstract final class IosDeploymentConstants {
  /// Hardcoded iOS SDK version written into Info.plist.
  static const String sdkVersion = '18.0';

  /// iOS SDK triple used for linking and plist metadata.
  static const String sdkTriple = 'iphoneos18.0';

  /// Info.plist key for the minimum OS version.
  static const String minimumOsVersionKey = 'MinimumOSVersion';
}

/// Constants for the generated Flutter-plugins Swift package.
@internal
abstract final class GeneratedPluginsConstants {
  /// `@_cdecl` symbol the generated Swift registrant exports.
  static const String podRegistrantSymbol = 'XcrossRegisterInstalledPods';
  static const String registrantSymbol = 'XcrossRegisterGeneratedPlugins';
}

/// Default values written into an iOS app bundle's Info.plist.
@internal
abstract final class PlistDefaults {
  /// Default CFBundleShortVersionString (FLUTTER_BUILD_NAME).
  static const String shortVersion = '1.0.0';

  /// Default CFBundleVersion (FLUTTER_BUILD_NUMBER).
  static const String bundleVersion = '1';

  /// Default CFBundleExecutable and product name.
  static const String executable = 'Runner';
}
