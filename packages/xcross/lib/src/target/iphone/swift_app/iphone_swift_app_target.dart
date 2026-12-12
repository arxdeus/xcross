// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/shared/ios_target.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

/// Device iOS policy for building Swift/Xcode apps.
@internal
final class IPhoneSwiftAppTarget<T extends PlatformHostInterface>
    extends BaseSwiftAppTarget<T>
    implements IPhoneTargetInterface<T> {
  IPhoneSwiftAppTarget(IPhoneTargetInterface<T> super.iosTarget);

  @override
  String get linkerPlatform => 'ios';

  @override
  String get compilerRtName => 'libclang_rt.ios.a';

  @override
  String get sdkConditionKey => 'iphoneos';

  @override
  String get xcframeworkLibraryPlatform => 'ios';

  @override
  String get swiftModuleSliceFilename => 'arm64-apple-ios.swiftmodule';

  @override
  bool get embedsEntitlements => true;

  @override
  bool get requiresArm64DeviceCapability => true;

  @override
  bool get embedsEmptyFrameworkStubs => false;

  @override
  bool matchesXcframeworkSlice({
    required String? supportedPlatform,
    required String? platformVariant,
    required List<String> architectures,
  }) =>
      supportedPlatform == 'ios' &&
      (platformVariant == null || platformVariant.isEmpty) &&
      architectures.contains('arm64');

  @override
  bool matchesSdkCondition(String condition) =>
      matchesWildcardCondition(condition, sdkConditionKey);

  @override
  String outputDirectory(String projectRoot) =>
      host.paths.context.join(projectRoot, 'build', 'xcross-ios');

  @override
  void validateOutput({required bool ipa}) {}

  @override
  Future<void> postAssembleSign(
    String appPath, {
    required String bundleId,
    required Log log,
  }) async {
    // Device code signing and provisioning run in the CLI signing stage.
  }
}
