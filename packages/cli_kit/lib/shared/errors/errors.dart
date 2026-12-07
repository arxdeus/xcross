// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

/// A user-facing error whose [message] is printed without a stack trace.
base class CliError implements Exception {
  CliError(this.message);

  final String message;

  @override
  String toString() => message;
}
