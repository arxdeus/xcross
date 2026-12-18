// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// Paths needed to drive Flutter hot reload, shared by the device launcher and
/// the hot reload controller.
@internal
final class HotReloadConfig {
  const HotReloadConfig({
    required this.dart,
    required this.frontendServer,
    required this.sdkRoot,
    required this.packageConfig,
    required this.entrypoint,
    required this.projectRoot,
    required this.outputDill,
    this.dartDefines = const [],
    this.frontendOptions = const [],
    this.verbose = false,
    this.warmDill,
  });

  /// Path to the `dart` (or `dartaotruntime`) executable.
  final String dart;

  /// Path to the `frontend_server` snapshot or AOT kernel.
  final String frontendServer;

  /// Flutter engine SDK root passed to `frontend_server --sdk-root`.
  final String sdkRoot;

  /// Path to `.dart_tool/package_config.json`.
  final String packageConfig;

  /// Dart entrypoint file (absolute path).
  final String entrypoint;

  /// Flutter project root directory.
  final String projectRoot;

  /// Output `.dill` path for incremental compilation.
  final String outputDill;

  /// The build's complete dart-defines (`FlutterBuildContext.dartDefines`)
  /// as `KEY=VALUE` strings, so a reload compiles with the same
  /// `FLUTTER_*` values as the installed kernel.
  final List<String> dartDefines;

  /// SDK-specific incremental compiler flags, in addition to debug options.
  final List<String> frontendOptions;

  /// Whether to emit verbose timing logs.
  final bool verbose;
  final String? warmDill;
}
