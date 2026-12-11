// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:meta/meta.dart';

/// Classification of an `ld64.lld` problem found in a PATH directory.
@internal
enum PathLinkerProblemKind {
  /// The linker failed the iOS link probe and cannot link for iOS.
  cannotLinkIos,

  /// The linker can link for iOS, but is an lld < 19 with the repairable
  /// Objective-C selector-stub defect.
  selectorStubDefect,
}

/// An `ld64.lld` problem found in one configured `environment.PATH` directory.
@internal
final class ConfiguredPathLinkerProblem {
  const ConfiguredPathLinkerProblem({
    required this.entry,
    required this.kind,
    required this.reason,
  });

  final String entry;
  final PathLinkerProblemKind kind;
  final String reason;
}

/// Finds directories whose `ld64.lld` cannot link for iOS or has a known
/// defect.
///
/// A Swift toolchain's bundled linker is the typical case. [directoryProblem]
/// reports only linkers that cannot link for iOS so `xcrun` does not reject
/// repairable defects such as lld < 19 selector-stub miswiring, while
/// [configuredProblems] also reports selector-stub defects for `doctor`.
@internal
final class PathLinkerGuard<T extends PlatformHostInterface> {
  PathLinkerGuard(this.toolchain);

  final DarwinToolchainResolver<T> toolchain;
  final Map<String, String?> _problems = {};

  T get _host => toolchain.host;

  /// Why `<directory>/ld64.lld` cannot link for iOS, or null when the
  /// directory is blank, has no `ld64.lld`, or has a usable one. Cached per
  /// directory.
  Future<String?> directoryProblem(String directory) async {
    if (directory.trim().isEmpty) return null;
    final key = _host.paths.pathKey(directory);
    if (_problems.containsKey(key)) return _problems[key];
    final linker = _linkerIn(directory);
    String? problem;
    if (_host.fileSystem.file(linker).existsSync()) {
      problem = await toolchain.probeIosSupport(linker);
    }
    return _problems[key] = problem;
  }

  /// Configured `environment.PATH` [entries] whose `ld64.lld` cannot link for
  /// iOS or has the repairable Objective-C selector-stub defect.
  ///
  /// Empty entries are skipped and duplicate directories (by host path key)
  /// are reported once, preserving the first spelling.
  Future<List<ConfiguredPathLinkerProblem>> configuredProblems(
    Iterable<String> entries,
  ) async {
    final seen = <String>{};
    final problems = <ConfiguredPathLinkerProblem>[];
    for (final entry in entries) {
      if (entry.trim().isEmpty) continue;
      final key = _host.paths.pathKey(entry);
      if (!seen.add(key)) continue;

      final linker = _linkerIn(entry);
      if (!_host.fileSystem.file(linker).existsSync()) continue;

      final iosProblem = await directoryProblem(entry);
      if (iosProblem != null) {
        problems.add(
          ConfiguredPathLinkerProblem(
            entry: entry,
            kind: PathLinkerProblemKind.cannotLinkIos,
            reason: iosProblem,
          ),
        );
        continue;
      }

      final defect = await toolchain.selectorStubDefect(linker);
      if (defect != null) {
        problems.add(
          ConfiguredPathLinkerProblem(
            entry: entry,
            kind: PathLinkerProblemKind.selectorStubDefect,
            reason: defect,
          ),
        );
      }
    }
    return problems;
  }

  String _linkerIn(String directory) => _host.paths.context.join(
    directory,
    _host.paths.executableName('ld64.lld'),
  );
}
