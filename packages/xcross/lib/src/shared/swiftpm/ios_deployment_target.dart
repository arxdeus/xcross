// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/shared/ios_build_platform.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';

@internal
final class IosDeploymentTarget {
  const IosDeploymentTarget(this.version, {required this.platform});

  static const fallbackVersion = '13.0';

  final String version;
  final IosBuildPlatformInterface platform;

  IosBuildPlatformInterface get target => platform;

  String get buildTriple => target.buildTriple(version);

  String get swiftSdkTriple => target.swiftSdkTriple;

  String get linkerPlatform => target.linkerPlatform;

  String get minimumVersionFlag => platform.minimumVersionFlag(version);

  String? compilerRuntime(String sdkBundle, HostFileSystemInterface files) {
    final name = switch (linkerPlatform) {
      'ios' => 'libclang_rt.ios.a',
      'ios-simulator' => 'libclang_rt.iossim.a',
      _ => null,
    };
    if (name == null) return null;
    return darwinCompilerRtLibrary(sdkBundle, files: files, libraryName: name);
  }
}
