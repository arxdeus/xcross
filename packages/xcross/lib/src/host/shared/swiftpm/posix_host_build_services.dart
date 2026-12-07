// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:darwin_sdk_kit/target/shared/ios_target.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/filesystem.dart';
import 'package:xcross/src/shared/swiftpm/host_build_services.dart';
import 'package:xcross/src/shared/swiftpm/sdk_identity.dart';

@internal
abstract class PosixSwiftPmHostBuildServices<T extends PlatformHostInterface>
    implements SwiftPmHostBuildServices<T> {
  PosixSwiftPmHostBuildServices({
    required this.target,
    required this.filesystem,
    required this.sdkIdentity,
  }) {
    if (!identical(target.host, filesystem.host)) {
      throw ArgumentError(
        'SwiftPM host services must share the configured target host',
      );
    }
  }
  @override
  final IosTarget<T> target;
  @override
  final SwiftPmFilesystem<T> filesystem;
  @override
  final SwiftPmSdkIdentity sdkIdentity;
  @override
  Future<void> stageBinaryFramework(
    String source,
    String destination, {
    bool? copy,
  }) =>
      filesystem.stageBinaryFramework(source, destination, copy: copy ?? false);
  @override
  Future<String?> cCompiler(String sysroot) => Future.value();
  @override
  Future<String?> cxxCompiler(String sysroot) => Future.value();
  @override
  Future<void> configureToolset(
    Map<String, Object> toolset,
    String linker,
    String? cc,
    String? cxx,
  ) => Future.value();
  @override
  Future<Map<String, Object>> buildToolchainIdentity(DarwinSdk? sdk) =>
      sdkIdentity.hostToolchainIdentity();
}
