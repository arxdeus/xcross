// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/host/shared/darwin_toolchain_locations.dart';

final class WindowsDarwinToolchainLocations
    implements DarwinToolchainLocationsInterface {
  const WindowsDarwinToolchainLocations(this.host);
  final WindowsHostInterface host;
  @override
  List<String> llvmToolDirectories() {
    const roots = {
      'ProgramFiles': 'LLVM',
      'ProgramW6432': 'LLVM',
      'ProgramFiles(x86)': 'LLVM',
      'LOCALAPPDATA': r'Programs\LLVM',
    };
    return [
      for (final root in roots.entries)
        if (_environmentValue(root.key) case final base? when base.isNotEmpty)
          host.paths.context.join(base, root.value, 'bin'),
    ];
  }

  String? _environmentValue(String name) =>
      host.environment.lookup(host.environment.values, name);

  @override
  String get linkerInstallationHint =>
      "The Swift toolchain's own ld64.lld cannot link Mach-O for iOS. Install stock LLVM lld 19 or newer with `xcross setup`, then put ld64.lld on PATH or add its directory to `toolchains.llvm` in the xcross config.";
  @override
  String get clangInstallationHint =>
      'Install LLVM with `xcross setup`, then put clang on PATH or add its directory to `toolchains.llvm` in the xcross config.';
}
