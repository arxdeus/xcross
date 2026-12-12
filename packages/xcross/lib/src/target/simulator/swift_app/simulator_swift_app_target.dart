// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/shared/ios_target.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/bundle/adhoc_bundle_signer.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

/// iOS Simulator policy for building and ad-hoc signing Swift/Xcode apps.
@internal
final class SimulatorSwiftAppTarget<T extends PlatformHostInterface>
    extends BaseSwiftAppTarget<T>
    implements SimulatorTargetInterface<T> {
  SimulatorSwiftAppTarget(SimulatorTargetInterface<T> super.iosTarget);

  @override
  String get linkerPlatform => 'ios-simulator';

  @override
  String get compilerRtName => 'libclang_rt.iossim.a';

  @override
  String get sdkConditionKey => 'iphonesimulator';

  @override
  String get xcframeworkLibraryPlatform => 'ios';

  @override
  String get swiftModuleSliceFilename =>
      'arm64-apple-ios-simulator.swiftmodule';

  @override
  bool get embedsEntitlements => false;

  @override
  bool get requiresArm64DeviceCapability => false;

  @override
  bool get embedsEmptyFrameworkStubs => true;

  @override
  bool matchesXcframeworkSlice({
    required String? supportedPlatform,
    required String? platformVariant,
    required List<String> architectures,
  }) =>
      supportedPlatform == 'ios' &&
      platformVariant == 'simulator' &&
      architectures.contains('arm64');

  @override
  bool matchesSdkCondition(String condition) =>
      matchesWildcardCondition(condition, sdkConditionKey);

  @override
  String outputDirectory(String projectRoot) =>
      host.paths.context.join(projectRoot, 'build', 'xcross-ios', 'simulator');

  @override
  void validateOutput({required bool ipa}) {
    if (ipa) {
      throw XcrossError(
        'Cannot build an .ipa archive for the iOS Simulator target.',
      );
    }
  }

  @override
  Future<void> postAssembleSign(
    String appPath, {
    required String bundleId,
    required Log log,
  }) => AdHocBundleSigner(
    fileSystem: host.fileSystem,
    paths: host.paths.context,
    log: log,
  ).signAppBundle(appPath, fallbackBundleId: bundleId, alignLinkedit: false);
}
