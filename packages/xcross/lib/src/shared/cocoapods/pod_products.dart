// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// The selected Pods aggregate's native inputs for the host application.
/// No CocoaPods product is itself an application entry point.
@internal
final class PodProducts {
  const PodProducts({
    required this.libraries,
    required this.modulesDir,
    this.moduleMaps = const [],
    this.headerPaths = const [],
    this.frameworkPaths = const [],
    this.linkFlags = const [],
    this.modules = const {},
  });

  final List<String> libraries;
  final String modulesDir;
  final List<String> moduleMaps;
  final List<String> headerPaths;
  final List<String> frameworkPaths;
  final List<String> linkFlags;
  final Map<String, String> modules;
}
