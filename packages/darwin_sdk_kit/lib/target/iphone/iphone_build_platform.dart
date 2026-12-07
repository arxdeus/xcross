// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:darwin_sdk_kit/target/shared/ios_build_platform.dart';

final class IPhoneBuildPlatform implements IosBuildPlatformInterface {
  const IPhoneBuildPlatform();
  @override
  String get sdkName => 'iphoneos';
  @override
  String get platformName => 'iPhoneOS';
  @override
  String get swiftSdkTriple => 'arm64-apple-ios';
  @override
  String get linkerPlatform => 'ios';
  @override
  String buildTriple(String minimumVersion) => 'arm64-apple-ios$minimumVersion';
  @override
  String minimumVersionFlag(String minimumVersion) =>
      '-miphoneos-version-min=$minimumVersion';
}
