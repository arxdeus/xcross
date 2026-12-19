// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:meta/meta.dart';

/// Build configuration for regular Swift / Xcode iOS builds.
@internal
enum SwiftConfiguration {
  debug,
  release;

  /// Xcode-style capitalized configuration name (`Debug` / `Release`).
  String get xcodeName => switch (this) {
    SwiftConfiguration.debug => 'Debug',
    SwiftConfiguration.release => 'Release',
  };

  /// SwiftPM CLI configuration name (`debug` / `release`).
  String get swiftPmName => name;
}

/// User-supplied build options for `xcross swift` commands.
@internal
@immutable
final class SwiftBuildOptions {
  const SwiftBuildOptions({
    this.configuration = SwiftConfiguration.debug,
    this.swiftBackend,
    this.projectPath,
    this.scheme,
    this.product,
    this.bundleId,
    this.appName,
    this.ipa = false,
  });

  final SwiftConfiguration configuration;

  /// Explicit `--swift-backend` override.
  final String? swiftBackend;

  /// Explicit `--project` path override (`Package.swift`, `.xcodeproj`, or
  /// `.xcworkspace`), absolute or relative to the project root.
  final String? projectPath;

  /// Explicit `--scheme` override for `.xcodeproj` / `.xcworkspace` builds.
  final String? scheme;

  /// Explicit `--product` override for SwiftPM packages declaring multiple
  /// products.
  final String? product;

  /// Explicit `--bundle-id` override.
  final String? bundleId;

  /// Explicit `--app-name` override.
  final String? appName;

  /// Whether to also package an `.ipa` archive (`--ipa`).
  final bool ipa;
}
