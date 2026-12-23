// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// A kernel compiled by the first build.
@internal
final class FlutterKernel {
  const FlutterKernel({
    required this.appDill,
    required this.dartPluginRegistrantUri,
  });

  final String appDill;

  /// URI of the Dart plugin registrant compiled into [appDill], or null
  /// without one; hot reload must reuse it.
  final String? dartPluginRegistrantUri;
}
