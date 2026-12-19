// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

@internal
abstract interface class SwiftPmCommandPolicy {
  String moduleCachePath({
    required String scratchPath,
    required String targetBuildDir,
  });

  Future<void> run({
    required Future<void> Function() build,
    required Future<bool> Function() repair,
    bool Function(Object error)? retryTransientFailure,
  });
}

@internal
final class NativeCommandPolicy implements SwiftPmCommandPolicy {
  const NativeCommandPolicy();

  @override
  String moduleCachePath({
    required String scratchPath,
    required String targetBuildDir,
  }) => p.join(targetBuildDir, 'ModuleCache');

  @override
  Future<void> run({
    required Future<void> Function() build,
    required Future<bool> Function() repair,
    bool Function(Object error)? retryTransientFailure,
  }) async {
    try {
      await build();
    } on Object {
      if (!await repair()) rethrow;
      await build();
    }
    await repair();
  }
}

@internal
final class SwiftBuildCommandPolicy implements SwiftPmCommandPolicy {
  const SwiftBuildCommandPolicy();

  @override
  String moduleCachePath({
    required String scratchPath,
    required String targetBuildDir,
  }) => p.join(scratchPath, 'out', 'ModuleCache.noindex');

  @override
  Future<void> run({
    required Future<void> Function() build,
    required Future<bool> Function() repair,
    bool Function(Object error)? retryTransientFailure,
  }) async {
    // An incremental build can hit a different locked product each time.
    // Bound the command even when every failure is new to the host.
    const maxRetries = 4;
    for (var retries = 0; ; retries++) {
      try {
        return await build();
      } on Object catch (error) {
        if (retries == maxRetries ||
            retryTransientFailure?.call(error) != true) {
          rethrow;
        }
      }
    }
  }
}
