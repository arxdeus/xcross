// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/build_execution.dart';

@internal
final class PosixSwiftPmBuildExecution<T extends PlatformHostInterface>
    implements SwiftPmBuildExecution<T> {
  PosixSwiftPmBuildExecution({required this.runner});
  final ProcessRunner<T> runner;
  @override
  Future<void> execute(SwiftPmBuildCommand command) => runner.runChecked(
    command.executable,
    command.arguments,
    environment: command.environment,
    label: 'swift build',
  );
  @override
  Future<void> recoverInterop({
    required Set<String> emitted,
    required SwiftPmBuildCommand command,
    required Object error,
    required StackTrace stack,
  }) => Future<void>.error(error, stack);
}
