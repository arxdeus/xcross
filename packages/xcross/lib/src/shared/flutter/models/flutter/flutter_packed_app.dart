// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// A built app plus what hot reload must reuse from its build.
@internal
final class FlutterPackedApp {
  const FlutterPackedApp({
    required this.appPath,
    required this.dartDefines,
    required this.dartPluginRegistrantUri,
  });

  final String appPath;

  /// The build's complete dart-defines (`FlutterBuildContext.dartDefines`).
  final List<String> dartDefines;

  /// URI of the Dart plugin registrant compiled into the app, or null
  /// without one.
  final String? dartPluginRegistrantUri;
}
