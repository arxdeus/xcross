// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:meta/meta.dart';

/// Finds directories whose `ld64.lld` cannot link for iOS.
///
/// A Swift toolchain's bundled linker is the typical case. Repairable defects
/// such as lld < 19 selector-stub miswiring are not rejected here because
/// xcross repairs their output.
@internal
final class PathLinkerGuard<T extends PlatformHostInterface> {
  PathLinkerGuard(this.toolchain);

  final DarwinToolchainResolver<T> toolchain;
  final Map<String, String?> _problems = {};

  T get _host => toolchain.host;

  /// Why `<directory>/ld64.lld` cannot link for iOS, or null when the
  /// directory has no `ld64.lld` or a usable one. Cached per directory.
  Future<String?> directoryProblem(String directory) async {
    final key = _host.paths.pathKey(directory);
    if (_problems.containsKey(key)) return _problems[key];
    final linker = _host.paths.context.join(
      directory,
      _host.paths.executableName('ld64.lld'),
    );
    String? problem;
    if (_host.fileSystem.file(linker).existsSync()) {
      problem = await toolchain.probeIosSupport(linker);
    }
    return _problems[key] = problem;
  }
}
