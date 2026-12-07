// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

final class DarwinSdk {
  const DarwinSdk(this.bundle);
  final String bundle;
  String get swiftSdkPath => bundle;
}
