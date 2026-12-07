// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/host/shared/darwin_toolchain_locations.dart';

final class LinuxDarwinToolchainLocations
    implements DarwinToolchainLocationsInterface {
  const LinuxDarwinToolchainLocations(this.host);
  final LinuxHostInterface host;
  @override
  List<String> llvmToolDirectories() {
    final directory = host.fileSystem.directory('/usr/lib');
    if (!directory.existsSync()) return const [];
    final names =
        directory
            .listSync()
            .map((entry) => host.paths.context.basename(entry.path))
            .where((name) => name.startsWith('llvm-'))
            .toList()
          ..sort(
            (a, b) => (int.tryParse(b.substring(5).split('.').first) ?? -1)
                .compareTo(int.tryParse(a.substring(5).split('.').first) ?? -1),
          );
    return [
      for (final name in names)
        host.paths.context.join('/usr/lib', name, 'bin'),
    ];
  }

  @override
  String get linkerInstallationHint =>
      'Install LLVM lld 19 or newer with `xcross setup`, then put ld64.lld on PATH or add its directory to `toolchains.llvm` in the xcross config.';
  @override
  String get clangInstallationHint =>
      'Install LLVM with `xcross setup`, then put clang on PATH or add its directory to `toolchains.llvm` in the xcross config.';
}
