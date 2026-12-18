// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// Builds only the named extension's aggregate, or returns null if absent.
@internal
typedef ExtensionPodBuilder =
    Future<PodProducts?> Function(String target, String minimumOs);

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
    this.embedFrameworks = const [],
    this.linkFlags = const [],
    this.modules = const {},
  });

  final List<String> libraries;
  final String modulesDir;
  final List<String> moduleMaps;
  final List<String> headerPaths;
  final List<String> frameworkPaths;

  /// Dynamic framework bundles and standalone dylibs selected for the app.
  final List<String> embedFrameworks;

  List<String> get dynamicFrameworks =>
      embedFrameworks.where((path) => path.endsWith('.framework')).toList();
  List<String> get dynamicLibraries =>
      embedFrameworks.where((path) => !path.endsWith('.framework')).toList();

  final List<String> linkFlags;
  final Map<String, String> modules;
}
