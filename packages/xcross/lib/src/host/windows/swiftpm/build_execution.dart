// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/host/windows/swiftpm/swift_build_shell.dart';
import 'package:xcross/src/host/windows/swiftpm/windows_swift_plan_repair.dart';
import 'package:xcross/src/shared/swiftpm/build_execution.dart';
import 'package:xcross/src/shared/swiftpm/command_policy.dart';
import 'package:xcross/src/shared/swiftpm/interop_consumer_repair.dart';

@internal
final class WindowsSwiftPmBuildExecution<T extends PlatformHostInterface>
    implements SwiftPmBuildExecution<T> {
  WindowsSwiftPmBuildExecution({
    required this.runner,
    required this.repair,
    required this.consumerRepair,
    this.moduleCacheRaceAttempts = 3,
  });
  final ProcessRunner<T> runner;
  final WindowsSwiftPlanRepair repair;
  final SwiftPmInteropConsumerRepair<T> consumerRepair;

  /// How many times one `swift build` runs when it keeps losing a Clang
  /// module cache race (see [isModuleCacheRace]).
  final int moduleCacheRaceAttempts;

  /// Whether a failed `swift build` lost a race on the shared implicit Clang
  /// module cache rather than hitting a genuine compile error.
  ///
  /// Native SwiftPM frontends can build the same SDK module concurrently.
  /// The losing frontend either cannot replace the `.pcm` the winner holds open ("unable to open
  /// output file ... operation not permitted") or sees the module twice under
  /// the same path ("module 'UIKit' is defined in both X and X"). Both were
  /// seen on windows-2022 and windows-11-arm and pass on a re-run.
  static bool isModuleCacheRace(Object error) {
    final text = error.toString().toLowerCase();
    // Our own timeout already waited the full budget.
    if (text.contains('and was killed')) return false;
    final lostOutput = RegExp(
      r"unable to open output file '[^']*\.pcm': "
      "'(?:operation not permitted|permission denied)",
    );
    final duplicated = RegExp(
      r"is defined in both '[^']*\.pcm' and '[^']*\.pcm'",
    );
    return lostOutput.hasMatch(text) || duplicated.hasMatch(text);
  }

  @override
  Future<void> execute(SwiftPmBuildCommand command) => executeCommand(command);

  Future<void> executeCommand(SwiftPmBuildCommand command) async {
    final environment = await swiftBuildShellEnvironment(runner, command);
    await runWithRetries(
      command,
      () => runner.runChecked(
        command.executable,
        command.arguments,
        environment: environment,
        captureAndEcho: true,
        label: 'swift build',
      ),
    );
  }

  @visibleForTesting
  Future<void> runWithRetries(
    SwiftPmBuildCommand command,
    Future<void> Function() build,
  ) {
    // A rebuild after plan repair shares the same cache retry budget.
    var attempt = 1;

    Future<void> buildWithModuleCacheRetries() async {
      while (true) {
        try {
          return await build();
        } on Object catch (error) {
          final canRetry =
              attempt < moduleCacheRaceAttempts && isModuleCacheRace(error);
          if (!canRetry) rethrow;

          runner.log.logTrace(
            'swift build lost a Clang module cache race (attempt $attempt of '
            '$moduleCacheRaceAttempts), clearing the module cache and retrying',
          );
          await _clearModuleCache(command);
          attempt++;
        }
      }
    }

    final isNative = command.policy is NativeCommandPolicy;
    return command.policy.run(
      build: isNative ? buildWithModuleCacheRetries : build,
      repair: () => repair.repairWindowsGeneratedBuildFiles(
        command.scratchPath,
        command.targetBuildDir,
        configuration: command.configuration,
      ),
    );
  }

  /// Drops the implicit module cache so the retry rebuilds every `.pcm` from
  /// scratch instead of tripping over the half-written or duplicated one.
  Future<void> _clearModuleCache(SwiftPmBuildCommand command) async {
    final path = command.policy.moduleCachePath(
      scratchPath: command.scratchPath,
      targetBuildDir: command.targetBuildDir,
    );
    final cache = runner.host.fileSystem.directory(
      runner.host.paths.ioPath(path),
    );
    try {
      if (cache.existsSync()) await cache.delete(recursive: true);
    } on Object catch (error) {
      // A file still held open is not fatal: the retry rebuilds around it.
      runner.log.logTrace('could not clear ${cache.path}: $error');
    }
  }

  @override
  Future<void> recoverInterop({
    required Set<String> emitted,
    required SwiftPmBuildCommand command,
    required Object error,
    required StackTrace stack,
  }) async {
    if (emitted.isEmpty) Error.throwWithStackTrace(error, stack);
    try {
      await consumerRepair.repairSwiftInteropConsumers(
        targetBuildDir: command.targetBuildDir,
        consumerProducts: command.consumerProducts,
      );
    } on Object {
      Error.throwWithStackTrace(error, stack);
    }
    await execute(command);
  }
}
