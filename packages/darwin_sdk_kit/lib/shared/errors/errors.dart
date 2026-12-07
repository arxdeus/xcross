// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

/// A user-facing error from Darwin/iOS SDK resolution or Xcode.xip extraction.
final class DarwinSdkError implements Exception {
  DarwinSdkError(this.message);

  final String message;

  @override
  String toString() => message;
}
