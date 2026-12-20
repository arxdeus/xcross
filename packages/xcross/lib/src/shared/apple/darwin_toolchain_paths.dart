// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// Fallback SDK version for `-platform_version` when the resolved SDK path is
/// an unversioned symlink such as `iPhoneOS.sdk`.
@internal
const defaultDarwinSdkVersion = '26.5';

/// The Darwin SDK bundle's own Swift resource directory
/// (`.../XcodeDefault.xctoolchain/usr/lib/swift`).
@internal
String darwinSwiftResourceDir(String darwinSdkBundle) => p.join(
  darwinSdkBundle,
  'Developer',
  'Toolchains',
  'XcodeDefault.xctoolchain',
  'usr',
  'lib',
  'swift',
);

/// The Darwin SDK bundle's toolchain header directory
/// (`.../XcodeDefault.xctoolchain/usr/include`), home of Swift's
/// `<swift/bridging>`. Apple's clang searches it after the SDK's own headers;
/// a cross host's clang and Swift's Clang importer do not, so it is passed
/// with `-idirafter` to keep that order.
@internal
String darwinToolchainIncludeDir(String darwinSdkBundle) => p.join(
  darwinSdkBundle,
  'Developer',
  'Toolchains',
  'XcodeDefault.xctoolchain',
  'usr',
  'include',
);

/// The clang built-in headers directory (`stdarg.h`, etc.) inside a Swift
/// resource directory, or null when absent.
@internal
String? darwinClangBuiltinsDir(
  String resourceDir,
  HostFileSystemInterface files,
) {
  final candidate = p.join(resourceDir, 'clang', 'include');
  return files.file(p.join(candidate, 'stdarg.h')).existsSync()
      ? candidate
      : null;
}

/// `libclang_rt.ios.a` (or the simulator variant) under
/// `.../XcodeDefault.xctoolchain/usr/lib/clang/<version>/lib/darwin/` in a
/// Darwin SDK bundle, or null when absent.
@internal
String? darwinCompilerRtLibrary(
  String darwinSdkBundle, {
  required HostFileSystemInterface files,
  String libraryName = 'libclang_rt.ios.a',
}) {
  final clangDir = p.join(
    darwinSdkBundle,
    'Developer',
    'Toolchains',
    'XcodeDefault.xctoolchain',
    'usr',
    'lib',
    'clang',
  );
  final clang = files.directory(clangDir);
  if (!clang.existsSync()) return null;
  final versions =
      clang
          .listSync()
          .whereType<Directory>()
          .map((entry) => p.basename(entry.path))
          .toList()
        ..sort((a, b) => b.compareTo(a));
  for (final versionName in versions) {
    final candidate = p.join(
      clangDir,
      versionName,
      'lib',
      'darwin',
      libraryName,
    );
    if (files.file(candidate).existsSync()) return candidate;
  }
  return null;
}

/// Version number extracted from an iOS SDK directory name, e.g.
/// `iPhoneOS18.5.sdk` -> `18.5`, or null for unversioned `iPhoneOS.sdk`.
@internal
String? darwinSdkVersion(String sdkPath) {
  final name = p.basenameWithoutExtension(sdkPath);
  final match = RegExp(r'^iPhone(?:OS|Simulator)([0-9.]+)$').firstMatch(name);
  final version = match?.group(1) ?? '';
  return version.isEmpty ? null : version;
}

/// The SDK's `System/Library/SubFrameworks` directory.
@internal
String darwinSubframeworksDir(String iosSdk) =>
    p.join(iosSdk, 'System', 'Library', 'SubFrameworks');
