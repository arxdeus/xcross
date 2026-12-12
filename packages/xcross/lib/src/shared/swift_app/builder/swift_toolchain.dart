// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/host/shared/darwin_toolchain_locations.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:darwin_sdk_kit/target/shared/ios_build_platform.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/build/apple_native_toolchain.dart';
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

/// Resolved cross-compilation toolchain paths for building Swift/ObjC/C/C++
/// iOS targets on any host OS.
@internal
final class SwiftToolchain<T extends PlatformHostInterface>
    implements AppleNativeToolchain {
  const SwiftToolchain({
    required this.target,
    required this.sdk,
    required this.sdkPath,
    required this.sdkVersion,
    required this.swiftc,
    required this.clang,
    required this.clangxx,
    required this.ld64Lld,
    required this.llvmAr,
    required this.swiftResourceDir,
    required this.clangBuiltinsDir,
    required this.compilerRtLibrary,
    required this.subframeworksDir,
    required this.commandLineSpiller,
  });

  final SwiftAppTarget<T> target;
  final DarwinSdk sdk;
  @override
  final String sdkPath;
  @override
  final String sdkVersion;
  @override
  final String swiftc;
  @override
  final String clang;
  @override
  final String clangxx;
  @override
  final String ld64Lld;
  @override
  final String llvmAr;
  @override
  final String swiftResourceDir;
  @override
  final String? clangBuiltinsDir;
  @override
  final String? compilerRtLibrary;
  @override
  final String? subframeworksDir;
  @override
  final CommandLineSpiller commandLineSpiller;

  @override
  IosBuildPlatformInterface get buildPlatform => target.buildPlatform;

  @override
  String? get sdkBundlePath => sdk.swiftSdkPath;
}

/// Resolves [SwiftToolchain] tools and Darwin SDK paths for [target].
@internal
final class SwiftToolchainResolver<T extends PlatformHostInterface> {
  SwiftToolchainResolver({
    required this.runner,
    required this.target,
    required this.darwinLocations,
    required this.commandLineSpiller,
    this.sdkInstallBundle,
  });

  final ProcessRunner<T> runner;
  final SwiftAppTarget<T> target;
  final DarwinToolchainLocationsInterface darwinLocations;
  final CommandLineSpiller commandLineSpiller;
  final String? sdkInstallBundle;

  /// Resolves all compiler, linker, archiver, and Darwin SDK paths.
  Future<SwiftToolchain<T>> resolve() async {
    final host = target.host;
    final fs = host.fileSystem;
    final sdkRepo = DarwinSdkRepository(
      host,
      log: runner.log,
      installBundle: sdkInstallBundle,
    );
    final sdk = sdkRepo.current();
    if (sdk == null) {
      throw XcrossError(
        'No Darwin Swift SDK installed. Run `xcross setup` or '
        '`xcross sdk install <Xcode.app|Xcode.xip>` first.',
      );
    }

    final sdkPath = sdkRepo.iosSdk(sdk, target: target.buildPlatform);
    final sdkVersion = darwinSdkVersion(sdkPath) ?? defaultDarwinSdkVersion;

    final resolver = DarwinToolchainResolver(runner, darwinLocations);
    final swiftc = await runner.locateTool('swiftc');
    final ld64Lld = await resolver.resolveLd64Lld();
    final clang = await resolver.resolveDarwinClang(sdkPath);
    final clangxx = await resolver.resolveDarwinClang(sdkPath, name: 'clang++');
    final llvmAr =
        await resolver.locateLlvmTool('llvm-ar') ?? await runner.which('ar');
    if (llvmAr == null) {
      throw XcrossError(
        "No 'llvm-ar' or 'ar' archiver found for creating iOS static libraries.",
      );
    }

    final swiftResourceDir = darwinSwiftResourceDir(sdk.bundle);
    final clangBuiltinsDir = darwinClangBuiltinsDir(swiftResourceDir, fs);
    final compilerRtLibrary = darwinCompilerRtLibrary(
      sdk.bundle,
      files: fs,
      libraryName: target.compilerRtName,
    );
    final subframeworks = darwinSubframeworksDir(sdkPath);
    final subframeworksDir = fs.directory(subframeworks).existsSync()
        ? subframeworks
        : null;

    return SwiftToolchain(
      target: target,
      sdk: sdk,
      sdkPath: sdkPath,
      sdkVersion: sdkVersion,
      swiftc: swiftc,
      clang: clang,
      clangxx: clangxx,
      ld64Lld: ld64Lld,
      llvmAr: llvmAr,
      swiftResourceDir: swiftResourceDir,
      clangBuiltinsDir: clangBuiltinsDir,
      compilerRtLibrary: compilerRtLibrary,
      subframeworksDir: subframeworksDir,
      commandLineSpiller: commandLineSpiller,
    );
  }
}
