// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:darwin_sdk_kit/target/shared/ios_target.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/filesystem.dart';
import 'package:xcross/src/shared/swiftpm/sdk_identity.dart';

@internal
abstract interface class SwiftPmHostBuildServices<
  T extends PlatformHostInterface
> {
  IosTarget<T> get target;
  SwiftPmFilesystem<T> get filesystem;
  SwiftPmSdkIdentity get sdkIdentity;

  /// Places the framework directory [source] at [destination]: a copy, or a
  /// link when [copy] is false (the host decides when it is null). Flutter
  /// stages `Flutter.xcframework` this way.
  Future<void> stageBinaryFramework(
    String source,
    String destination, {
    bool? copy,
  });
  Future<String?> cCompiler(String sysroot);
  Future<String?> cxxCompiler(String sysroot);
  Future<void> configureToolset(
    Map<String, Object> toolset,
    String linker,
    String? cc,
    String? cxx,
  );
  Future<Map<String, Object>> buildToolchainIdentity(DarwinSdk? sdk);
  Future<void> rewriteDylib(String path, Set<String> names);
}
