// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/host/shared/compose/posix_compose_host.dart';
import 'package:xcross/src/shared/errors/errors.dart';

@internal
final class LinuxComposeHost<T extends LinuxHostInterface>
    extends PosixComposeHost<T> {
  LinuxComposeHost(super.host) {
    if (!isX64Architecture(host.architecture)) {
      throw XcrossError(
        'Compose on Linux ARM64 requires a Kotlin/Native Linux ARM64 host compiler and matching JNI/LLVM dependencies, which upstream does not publish. linuxArm64 is a compilation target, not a supported compiler host. Use a Linux x64 or macOS host.',
      );
    }
  }
  @override
  String get classifier => 'linux-x86_64';
  @override
  String get konanTarget => 'linux_x64';
  @override
  bool supportsJavaArchitecture(String architecture) =>
      isX64Architecture(architecture);
  @override
  List<String> installationArtifacts(String version) => [
    hostArtifact(version),
    'kotlin-native-prebuilt-$version-macos-x86_64.tar.gz',
  ];
}
