// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/errors/errors.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/host/windows/swiftpm/windows_swift_plan_repair.dart';
import 'package:xcross/src/shared/swiftpm/build_execution.dart';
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
  /// Implicit module locks are disabled on Windows (they deadlock there, see
  /// `SwiftPmBuildPlan.noImplicitModuleLockArguments`), so parallel frontends
  /// build the same SDK module at once. On Windows the losing frontend then
  /// either cannot replace the `.pcm` the winner holds open ("unable to open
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

  // Match the runChecked header, not a nested command failure in the output.
  static bool _isSmallVectorAssertion(Object error) {
    if (error is! CliError ||
        !error.message.startsWith(
          'command failed (-1073741795: 0xC000001D STATUS_ILLEGAL_INSTRUCTION): ',
        )) {
      return false;
    }
    final text = error.message.replaceAll(r'\', '/');
    if (RegExp(
      'error:|and was killed|timed out',
      caseSensitive: false,
    ).hasMatch(text)) {
      return false;
    }
    return RegExp(
      r'^Assertion failed: idx < size\(\), file [^\r\n]*/llvm/ADT/SmallVector\.h, line 292\r?$',
      multiLine: true,
    ).hasMatch(text);
  }

  static ({String reason, Set<String> keys})? _transientFailure(Object error) {
    if (_isSmallVectorAssertion(error)) {
      return (
        reason: 'hit the LLVM SmallVector assertion',
        keys: {'assertion'},
      );
    }
    if (error is! CliError ||
        !error.message.startsWith('command failed (1): ')) {
      return null;
    }
    final text = error.message.replaceAll(r'\', '/');
    if (RegExp(
      r'and was killed|timed out|sdk[^\n]*(?:not found|does not exist|missing|unavailable)|'
      r'(?:missing|unable to find|cannot find|could not find|no such) [^\n]*sdk',
      caseSensitive: false,
    ).hasMatch(text)) {
      return null;
    }
    // A word boundary ignores echoed Swift declarations like FlutterError:.
    final diagnostic = RegExp(r'\berror:', caseSensitive: false);
    final errors = text
        .split('\n')
        .map((line) => line.trim())
        // Swift can include an underlying OS error in a nonfatal warning.
        .where(
          (line) => !line.startsWith('warning: ') && diagnostic.hasMatch(line),
        )
        .toList();
    if (errors.isEmpty ||
        errors.last != 'error: Build failed' ||
        errors.any((line) => diagnostic.allMatches(line).length != 1)) {
      return null;
    }
    // On Windows Swift Build touches a bundle via `copy /b bundle +,,`,
    // which also opens the files in it and can hit a sharing violation.
    const sharingViolation =
        'The process cannot access the file because it is being used by another process.';
    final failures = errors.length - 1;
    if (failures > 0 && sharingViolation.allMatches(text).length == failures) {
      final paths = <String>{};
      for (final line in errors.take(failures)) {
        final path = _bundleTouch.firstMatch(line)?.group(1);
        if (path == null) return null;
        paths.add(path.toLowerCase().replaceAll('//', '/'));
      }
      return (reason: 'could not touch a locked resource bundle', keys: paths);
    }
    if (failures >= 2 && errors[failures - 1].startsWith('error: CompileC ')) {
      final module = _failedSdkImport(text, errors.sublist(0, failures - 1));
      if (module != null) {
        return (
          reason: 'failed importing SDK module $module',
          keys: {'sdk:$module'},
        );
      }
    }
    return null;
  }

  static final _bundleTouch = RegExp(
    r'^error: Touch (.+\.bundle) failed with a nonzero exit code\.',
  );

  static final _sdkImportFailure = RegExp(
    r'\.sdk/System/Library/Frameworks/(\w+)\.framework/Headers/[^:]+\.h:\d+:\d+: '
    r"fatal error: could not build module '([\w.]+)'$",
  );
  static final _sourceImportFailure = RegExp(
    r"^(.+:\d+:)\d+: fatal error: could not build module '([\w.]+)'$",
  );

  // Clang reports the innermost import first. Only retry a source import
  // when its entire failure chain is inside the SDK and its location matches
  // the compiler's module build trace.
  static String? _failedSdkImport(String text, List<String> diagnostics) {
    final source = diagnostics.last;
    final origin = _sourceImportFailure.firstMatch(source);
    if (origin == null) return null;
    final module = origin[2]!;
    var expected = module;
    for (final line in diagnostics.reversed.skip(1)) {
      final nested = _sdkImportFailure.firstMatch(line);
      if (nested == null || nested[1] != expected) return null;
      expected = nested[2]!;
    }
    if (source.endsWith(
      "/DerivedSources/resource_bundle_accessor.h:1:9: fatal error: could not build module 'Foundation'",
    )) {
      return module;
    }
    if (diagnostics.length == 1 ||
        !text.contains(
          "While building module '$module' imported from ${origin[1]}",
        )) {
      return null;
    }
    return module;
  }

  Future<void> executeCommand(SwiftPmBuildCommand command) => runWithRetries(
    command,
    () => runner.runChecked(
      command.executable,
      command.arguments,
      environment: command.environment,
      captureAndEcho: true,
      label: 'swift build',
    ),
  );

  @visibleForTesting
  Future<void> runWithRetries(
    SwiftPmBuildCommand command,
    Future<void> Function() build,
  ) {
    var attempt = 1;
    final retried = <String>{};
    return command.policy.run(
      build: () async {
        while (true) {
          try {
            return await build();
          } on Object catch (error) {
            if (attempt >= moduleCacheRaceAttempts ||
                !isModuleCacheRace(error)) {
              rethrow;
            }
            runner.log.logTrace(
              'swift build lost a Clang module cache race (attempt $attempt of '
              '$moduleCacheRaceAttempts), clearing the module cache and retrying',
            );
            await _clearModuleCache(command);
            attempt++;
          }
        }
      },
      repair: () => repair.repairWindowsGeneratedBuildFiles(
        command.scratchPath,
        command.targetBuildDir,
        configuration: command.configuration,
      ),
      retryTransientFailure: (error) {
        final failure = _transientFailure(error);
        if (failure == null || failure.keys.any(retried.contains)) return false;
        retried.addAll(failure.keys);
        runner.log.logTrace('swift-build ${failure.reason}, retrying');
        return true;
      },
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
