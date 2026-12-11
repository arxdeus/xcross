// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// The version pair every bundle in an app must agree on.
///
/// iOS requires an embedded app extension's `CFBundleShortVersionString` and
/// `CFBundleVersion` to match its host app's; installd rejects a mismatched
/// pair, and a stale extension version silently breaks upgrades.
@internal
@immutable
final class IosBundleVersions {
  const IosBundleVersions({
    required this.shortVersion,
    required this.bundleVersion,
    this.shortVersionSource = VersionSource.fallback,
    this.bundleVersionSource = VersionSource.fallback,
  });

  /// Fallbacks matching Flutter's own defaults.
  static const fallback = IosBundleVersions(
    shortVersion: '1.0.0',
    bundleVersion: '1',
  );

  /// `CFBundleShortVersionString`, from `MARKETING_VERSION`.
  final String shortVersion;

  /// `CFBundleVersion`, from `CURRENT_PROJECT_VERSION`.
  final String bundleVersion;

  final VersionSource shortVersionSource;
  final VersionSource bundleVersionSource;

  /// `1.0.7 (7) · name: pubspec.yaml · number: pubspec.yaml` (logged after
  /// a `Version` label).
  String describe() =>
      '$shortVersion ($bundleVersion) · name: '
      '${shortVersionSource.nameLabel} · number: '
      '${bundleVersionSource.numberLabel}';

  @override
  String toString() => '$shortVersion ($bundleVersion)';
}

/// Where a bundle version value came from, in precedence order:
/// CLI flags > `pubspec.yaml` > xcconfig > `project.pbxproj` > defaults.
@internal
enum VersionSource {
  flag('--build-name', '--build-number'),
  pubspec('pubspec.yaml', 'pubspec.yaml'),
  xcconfig('xcconfig', 'xcconfig'),
  projectFile('project.pbxproj', 'project.pbxproj'),
  fallback('default', 'default');

  const VersionSource(this.nameLabel, this.numberLabel);

  final String nameLabel;
  final String numberLabel;
}
