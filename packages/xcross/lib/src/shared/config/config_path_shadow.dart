// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/config/config.dart';

/// Finds `environment.PATH` entries that put a `clang`, `clang++` or
/// `ld64.lld` ahead of the one `xcross flutter doctor` selects for iOS.
///
/// Child processes such as native-assets hooks run those tools from `PATH`,
/// so a Swift toolchain's `bin` listed there makes them pick its host-only
/// clang and lld even though xcross itself resolves a stock LLVM.
/// ([#148](https://github.com/arxdeus/xcross/issues/148))
@internal
final class ConfigPathShadowCheck<T extends PlatformHostInterface> {
  ConfigPathShadowCheck({
    required this.runner,
    required this.toolchain,
    required this.iosSysroot,
  });

  final ProcessRunner<T> runner;
  final DarwinToolchainResolver<T> toolchain;

  /// The iPhoneOS SDK sysroot clang is probed against, or null when no Darwin
  /// SDK is installed (the clang checks are skipped then).
  final Future<String?> Function() iosSysroot;

  /// One human-readable warning per shadowed tool, empty when none is.
  Future<List<String>> warnings(XcrossConfig config) async {
    final overrides = switch (config.environment['PATH']) {
      final List<String> paths => paths,
      _ => const <String>[],
    };
    if (overrides.isEmpty) return const [];
    final host = runner.host;
    final environment = host.environment;
    final childPath = environment.joinPathList([
      ...overrides,
      ?environment.lookup(environment.values, 'PATH'),
    ]);
    final childEnvironment = environment.overlay(runner.effectiveEnvironment, {
      'PATH': childPath,
    });
    final overrideKeys = {for (final dir in overrides) _key(dir)};

    final result = <String>[];
    String? sysroot;
    var sysrootLoaded = false;
    for (final tool in _tools) {
      final first = await runner.which(
        tool,
        environment: childEnvironment,
        useConfiguration: false,
      );
      if (first == null) continue;
      final dir = host.paths.context.dirname(first);
      if (!overrideKeys.contains(_key(dir))) continue;

      final String selected;
      try {
        if (tool == 'ld64.lld') {
          selected = await toolchain.resolveLd64Lld();
        } else {
          if (!sysrootLoaded) {
            sysroot = await iosSysroot();
            sysrootLoaded = true;
          }
          final root = sysroot;
          if (root == null) continue;
          selected = await toolchain.resolveDarwinClang(root, name: tool);
        }
      } on Object {
        // Doctor reports a tool it cannot resolve itself.
        continue;
      }
      if (_key(selected) == _key(first)) continue;
      result.add(
        'environment.PATH entry $dir puts $first ahead of $selected, the '
        '$tool `xcross flutter doctor` selects for iOS. Native-assets hooks '
        'and other child processes that run `$tool` from PATH will use '
        '$first. Remove $dir from environment.PATH unless that $tool can '
        'target iOS.',
      );
    }
    return result;
  }

  static const _tools = ['clang', 'clang++', 'ld64.lld'];

  String _key(String path) {
    final paths = runner.host.paths;
    return paths.pathKey(paths.context.normalize(paths.context.absolute(path)));
  }
}
