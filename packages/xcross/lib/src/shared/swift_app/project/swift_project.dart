// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_config.dart';
import 'package:xcross/src/shared/swift_app/project/swiftpm_manifest_info.dart';

/// Container format discovered for a regular Swift iOS project.
@internal
enum SwiftProjectKind { swiftPackage, xcodeProject, xcodeWorkspace }

/// Resolved descriptor for a SwiftPM or Xcode iOS project.
@internal
@immutable
final class SwiftProject {
  const SwiftProject({
    required this.root,
    required this.kind,
    required this.containerPath,
    this.projectConfigPath,
    this.projectConfig,
    this.scheme,
    this.product,
    this.bundleId,
    this.appName,
    this.iosDeploymentTarget,
    this.manifestInfo,
  });

  /// Normalized root directory containing the project.
  final String root;

  /// Discovered project container kind.
  final SwiftProjectKind kind;

  /// Path to `Package.swift` (or `Package@swift-*.swift`), `*.xcodeproj`, or
  /// `*.xcworkspace`.
  final String containerPath;

  /// Path to `xcross_project.yaml` in [root] when its `swift:` section is
  /// present, otherwise `null`.
  final String? projectConfigPath;

  /// Parsed `swift:` section from `xcross_project.yaml` when present, otherwise
  /// `null`.
  final SwiftProjectConfig? projectConfig;

  /// Selected Xcode scheme name (always `null` for [SwiftProjectKind.swiftPackage]).
  final String? scheme;

  /// Selected SwiftPM product or Xcode target/product name when known.
  final String? product;

  /// Resolved application bundle identifier when known.
  final String? bundleId;

  /// Resolved application display/executable name when known.
  final String? appName;

  /// Resolved minimum iOS deployment target (for example `'17.0'`), when known.
  final String? iosDeploymentTarget;

  /// Optional parsed SwiftPM manifest metadata from fallback inspection when
  /// [kind] is [SwiftProjectKind.swiftPackage].
  final SwiftPmManifestInfo? manifestInfo;
}
