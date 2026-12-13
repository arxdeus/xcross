// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:darwin_sdk_kit/target/shared/ios_build_platform.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';

/// Shared toolchain descriptor for compiling and linking Apple iOS targets
/// across Swift/Xcode, Compose, and Flutter frontends.
@internal
interface class AppleNativeToolchain {
  const AppleNativeToolchain({
    required this.buildPlatform,
    required this.sdkPath,
    required this.sdkVersion,
    required this.ld64Lld,
    this.commandLineSpiller,
    this.sdkBundlePath,
    this.swiftc,
    this.clang,
    this.clangxx,
    this.llvmAr,
    this.swiftResourceDir,
    this.clangBuiltinsDir,
    this.compilerRtLibrary,
    this.subframeworksDir,
  });

  final IosBuildPlatformInterface buildPlatform;
  final String sdkPath;
  final String sdkVersion;
  final String ld64Lld;
  final CommandLineSpiller? commandLineSpiller;
  final String? sdkBundlePath;
  final String? swiftc;
  final String? clang;
  final String? clangxx;
  final String? llvmAr;
  final String? swiftResourceDir;
  final String? clangBuiltinsDir;
  final String? compilerRtLibrary;
  final String? subframeworksDir;
}
