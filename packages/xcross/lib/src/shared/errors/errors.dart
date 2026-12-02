// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// A user-facing error. Its [message] is printed without a Dart stack trace.
@internal
final class XcrossError implements Exception {
  XcrossError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A user-facing command failure with a process exit status.
@internal
final class XcrossCommandError implements Exception {
  XcrossCommandError(this.message, {this.exitCode = 1});

  final String message;
  final int exitCode;

  @override
  String toString() => message;
}
