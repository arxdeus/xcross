// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// The iOS build inputs of a pod, independent of its Ruby or JSON syntax.
@internal
@immutable
final class PodSpec {
  const PodSpec({
    required this.name,
    this.version,
    this.moduleName,
    this.deploymentTarget,
    this.swiftVersion,
    this.sourceFiles = const [],
    this.excludeFiles = const [],
    this.publicHeaders = const [],
    this.privateHeaders = const [],
    this.headerMappingsDir,
    this.headerDir,
    this.frameworks = const [],
    this.weakFrameworks = const [],
    this.libraries = const [],
    this.compilerFlags = const [],
    this.requiresArc = true,
    this.xcconfig = const {},
    this.dependencies = const {},
    this.resources = const [],
    this.resourceBundles = const {},
    this.vendoredFrameworks = const [],
    this.vendoredLibraries = const [],
  });

  final String name;
  final String? version;
  final String? moduleName;
  final String? deploymentTarget;
  final String? swiftVersion;
  final List<String> sourceFiles;
  final List<String> excludeFiles;
  final List<String> publicHeaders;
  final List<String> privateHeaders;
  final String? headerMappingsDir;
  final String? headerDir;
  final List<String> frameworks;
  final List<String> weakFrameworks;
  final List<String> libraries;
  final List<String> compilerFlags;
  final bool requiresArc;
  final Map<String, String> xcconfig;
  final Map<String, List<String>> dependencies;
  final List<String> resources;
  final Map<String, List<String>> resourceBundles;
  final List<String> vendoredFrameworks;
  final List<String> vendoredLibraries;

  String get module =>
      moduleName ??
      (headerDir ?? name).replaceAll(RegExp('[^a-zA-Z0-9_]'), '_');
}

@internal
typedef PodInput = ({PodSpec spec, String root});
