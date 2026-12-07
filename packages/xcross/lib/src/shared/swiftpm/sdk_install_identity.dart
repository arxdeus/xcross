// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/cli/basic/sdk_install.dart';
import 'package:xcross/src/shared/swiftpm/sdk_identity.dart';

@internal
final class SdkInstallSwiftPmIdentity<T extends PlatformHostInterface>
    implements SwiftPmSdkIdentity {
  const SdkInstallSwiftPmIdentity(
    this.install, {
    required this.platformIdentity,
  });
  final SdkInstall<T> install;
  @override
  final String platformIdentity;
  @override
  Future<Map<String, Object>> sdkBuildIdentity(String root) =>
      install.sdkBuildIdentity(root);
  @override
  Future<Map<String, Object>> hostToolchainIdentity() =>
      install.hostToolchainIdentity();
  @override
  Future<String?> hostToolchainMismatch(String root) =>
      install.hostToolchainMismatch(root);
  @override
  String mismatchGuidance(String? detail) =>
      SdkInstall.mismatchGuidance(detail);
  @override
  Future<Map<String, Object>> swiftPmBuildToolchainIdentity({
    required String cCompilerPath,
    required String cxxCompilerPath,
    required String linkerPath,
    required String librarianPath,
  }) => install.swiftPmBuildToolchainIdentity(
    cCompilerPath: cCompilerPath,
    cxxCompilerPath: cxxCompilerPath,
    linkerPath: linkerPath,
    librarianPath: librarianPath,
  );
}
