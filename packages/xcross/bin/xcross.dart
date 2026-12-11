// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:xcross/src/composition/native_runtime.dart';

Future<void> main(List<String> args) async {
  final code = await runNativeXcrossCli(args);
  await _exit(code);
}

/// Terminate explicitly once the command is done.
///
/// Setting [exitCode] alone waits for the event loop to drain, and any
/// lingering stdin subscription, socket, HTTP client, timer, or child process
/// (after `q`, an auth failure, or any other error path) keeps the CLI
/// hanging forever. Flush first so the final lines are not lost.
Future<Never> _exit(int code) async {
  try {
    await Future.wait([
      stdout.flush(),
      stderr.flush(),
    ]).timeout(const Duration(seconds: 2));
  } on Object {
    // Best effort; a wedged stdout must not block termination.
  }
  exit(code);
}
