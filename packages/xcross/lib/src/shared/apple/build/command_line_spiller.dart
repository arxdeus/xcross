// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:meta/meta.dart';

/// Host policy for shortening tool argument lists that exceed platform command
/// line limits (for example by spilling flags into `@file` response files on
/// Windows).
@internal
abstract interface class CommandLineSpiller {
  /// Returns [arguments] unchanged or rewritten to reference a response file
  /// under [scratchDirectory] for [toolName].
  Future<List<String>> spillIfNeeded(
    List<String> arguments, {
    required String scratchDirectory,
    required String toolName,
  });
}

/// Platform-neutral [CommandLineSpiller] that returns arguments unchanged.
@internal
final class PassthroughCommandLineSpiller implements CommandLineSpiller {
  const PassthroughCommandLineSpiller();

  @override
  Future<List<String>> spillIfNeeded(
    List<String> arguments, {
    required String scratchDirectory,
    required String toolName,
  }) => Future<List<String>>.value(arguments);
}
