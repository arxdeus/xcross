// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/shared/ios_build_platform.dart';
import 'package:darwin_sdk_kit/target/shared/ios_target.dart';
import 'package:meta/meta.dart';

/// Target-specific policy for building and assembling a Swift/Xcode iOS app.
@internal
abstract interface class SwiftAppTarget<T extends PlatformHostInterface>
    implements IosTarget<T> {
  IosTarget<T> get iosTarget;

  /// Linker `-platform_version` platform name (`ios` or `ios-simulator`).
  String get linkerPlatform;

  /// Name of the clang compiler-rt archive (`libclang_rt.ios*.a`).
  String get compilerRtName;

  /// Condition key used by Xcode `[sdk=...]` build settings.
  String get sdkConditionKey;

  /// Platform name inside `.xcframework/Info.plist` (`SupportedPlatform`).
  String get xcframeworkLibraryPlatform;

  /// Filename inside a `.framework/Modules/<Name>.swiftmodule/` bundle
  /// (`arm64-apple-ios.swiftmodule` vs `arm64-apple-ios-simulator.swiftmodule`).
  String get swiftModuleSliceFilename;

  /// Whether assembled executables embed `XCrossEntitlements` / code-sign
  /// entitlements directly.
  bool get embedsEntitlements;

  /// Whether `Info.plist` `UIRequiredDeviceCapabilities` includes `arm64`.
  bool get requiresArm64DeviceCapability;

  /// Whether static frameworks linked into the app need empty stub
  /// frameworks embedded so dyld/dynamic lookup succeeds at runtime.
  bool get embedsEmptyFrameworkStubs;

  /// Whether an `.xcframework` `AvailableLibraries` entry matches this target.
  bool matchesXcframeworkSlice({
    required String? supportedPlatform,
    required String? platformVariant,
    required List<String> architectures,
  });

  /// Whether an Xcode `[sdk=<condition>]` selector matches this target.
  bool matchesSdkCondition(String condition);

  /// Output root directory for built bundles (`.app` / `.ipa`).
  String outputDirectory(String projectRoot);

  /// Scratch/intermediates directory isolated per target under [outputDirectory].
  String intermediatesDirectory(String projectRoot);

  /// Validates requested output flags (e.g. rejects `--ipa` on simulator).
  void validateOutput({required bool ipa});

  /// Runs any target-required signing step immediately after assembling `.app`.
  Future<void> postAssembleSign(
    String appPath, {
    required String bundleId,
    required Log log,
  });
}

/// Shared base implementation for [SwiftAppTarget] variants.
@internal
abstract base class BaseSwiftAppTarget<T extends PlatformHostInterface>
    implements SwiftAppTarget<T> {
  BaseSwiftAppTarget(this.iosTarget);

  @override
  final IosTarget<T> iosTarget;

  @override
  T get host => iosTarget.host;

  @override
  IosBuildPlatformInterface get buildPlatform => iosTarget.buildPlatform;

  @override
  String intermediatesDirectory(String projectRoot) =>
      host.paths.context.join(outputDirectory(projectRoot), 'intermediates');

  /// Evaluates a normalized lowercase `[sdk=...]` wildcard pattern against
  /// accepted literals for a concrete target.
  @protected
  bool matchesWildcardCondition(String condition, String sdkKey) {
    final normalized = condition.trim().toLowerCase();
    if (normalized.isEmpty || normalized == '*') return true;
    if (normalized == sdkKey) return true;
    if (normalized.endsWith('*')) {
      final stem = normalized.substring(0, normalized.length - 1);
      return sdkKey.startsWith(stem);
    }
    return false;
  }
}
