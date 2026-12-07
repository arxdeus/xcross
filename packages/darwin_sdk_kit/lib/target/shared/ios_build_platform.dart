// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

abstract interface class IosBuildPlatformInterface {
  String get sdkName;
  String get platformName;
  String get swiftSdkTriple;
  String get linkerPlatform;
  String buildTriple(String minimumVersion);
  String minimumVersionFlag(String minimumVersion);
}
