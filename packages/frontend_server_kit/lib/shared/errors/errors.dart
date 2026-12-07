// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

/// A user-facing error from the frontend_server session driver.
final class FrontendServerException implements Exception {
  FrontendServerException(this.message);

  final String message;

  @override
  String toString() => message;
}
