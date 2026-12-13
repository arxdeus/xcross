// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';

/// The base Xcode configuration name for [mode]
/// (`Debug`/`Profile`/`Release`), before any flavor suffix.
@internal
String xcodeBaseConfiguration(FlutterBuildMode mode) => switch (mode) {
  FlutterBuildMode.debug => 'Debug',
  FlutterBuildMode.profile => 'Profile',
  FlutterBuildMode.release => 'Release',
};
