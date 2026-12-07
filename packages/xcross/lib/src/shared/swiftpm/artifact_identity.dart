// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/sdk_identity.dart';
import 'package:xcross/src/shared/swiftpm/toolchain.dart';

@internal
final class SwiftPmArtifactIdentity {
  const SwiftPmArtifactIdentity({
    required this.platform,
    required this.toolchain,
    required this.sdk,
  });
  final String platform;
  final String toolchain;
  final String sdk;
}

@internal
abstract interface class SwiftPmArtifactIdentities {
  Future<SwiftPmArtifactIdentity> resolve();
}

@internal
final class SwiftPmArtifactIdentityResolver<T extends PlatformHostInterface>
    implements SwiftPmArtifactIdentities {
  SwiftPmArtifactIdentityResolver({
    required this.repository,
    required this.sdkIdentity,
    required this.toolchain,
  });
  final DarwinSdkRepository<T> repository;
  final SwiftPmSdkIdentity sdkIdentity;
  final SwiftPmToolchain<T> toolchain;
  @override
  Future<SwiftPmArtifactIdentity> resolve() async {
    final sdk = repository.current();
    return SwiftPmArtifactIdentity(
      platform: sdkIdentity.platformIdentity,
      sdk: jsonEncode(
        sdk == null
            ? const <String, Object>{}
            : await sdkIdentity.sdkBuildIdentity(sdk.swiftSdkPath),
      ),
      toolchain: jsonEncode(await toolchain.resolveBuildToolchainIdentity(sdk)),
    );
  }
}
