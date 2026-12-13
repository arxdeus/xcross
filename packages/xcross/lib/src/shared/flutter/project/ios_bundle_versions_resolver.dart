// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/build_settings/xcconfig.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/flutter/build/ios_bundle_versions.dart';

@internal
final class IosBundleVersionsResolver {
  IosBundleVersionsResolver(this.fileSystem, this.projects, this.xcconfigs);

  final HostFileSystemInterface fileSystem;
  final PbxProjectReader projects;
  final XcconfigResolver xcconfigs;

  /// Resolve the application target's versions in precedence order:
  /// CLI flags > `pubspec.yaml` > selected xcconfig > `project.pbxproj` >
  /// defaults, independently for version name and build number.
  ///
  /// Xcode expands `$(MARKETING_VERSION)` / `$(CURRENT_PROJECT_VERSION)` from
  /// the *application* target's build settings, so those are read here rather
  /// than taking whichever value appears first in the file (which, in a
  /// project with extensions, is usually an extension's).
  IosBundleVersions resolve(
    String projectRoot, {
    String? buildName,
    String? buildNumber,
    String? pubspecBuildName,
    String? pubspecBuildNumber,
    String baseConfiguration = 'Debug',
    String? flavor,
    String sdk = 'iphoneos',
  }) {
    final pbxprojPath = projects.findPbxproj(projectRoot);
    final project = pbxprojPath == null
        ? null
        : projects.parseFile(pbxprojPath);
    final target = project == null ? null : _applicationTarget(project);
    final configuration =
        project?.configurationName(baseConfiguration, flavor) ??
        baseConfiguration;
    final baseConfigurationPaths = project == null || target == null
        ? const <String>[]
        : project.baseConfigurationPaths(
            target,
            preferredConfiguration: configuration,
          );
    final xcconfig = _readXcconfig(
      projectRoot,
      baseConfigurationPaths: baseConfigurationPaths,
      baseConfiguration: baseConfiguration,
      configuration: configuration,
      sdk: sdk,
    );
    final settings = project == null || target == null
        ? const <String, Object?>{}
        : project.buildSettings(target, preferredConfiguration: configuration);
    return decide(
      buildName: buildName,
      buildNumber: buildNumber,
      pubspecBuildName: pubspecBuildName,
      pubspecBuildNumber: pubspecBuildNumber,
      xcconfigBuildName: _xcconfigValue(
        xcconfig,
        'MARKETING_VERSION',
        'FLUTTER_BUILD_NAME',
      ),
      xcconfigBuildNumber: _xcconfigValue(
        xcconfig,
        'CURRENT_PROJECT_VERSION',
        'FLUTTER_BUILD_NUMBER',
      ),
      projectBuildName: _setting(settings, 'MARKETING_VERSION'),
      projectBuildNumber: _setting(settings, 'CURRENT_PROJECT_VERSION'),
    );
  }

  /// The precedence itself, independent of any file: flag > pubspec >
  /// xcconfig > project file > default, separately for name and number.
  @visibleForTesting
  static IosBundleVersions decide({
    String? buildName,
    String? buildNumber,
    String? pubspecBuildName,
    String? pubspecBuildNumber,
    String? xcconfigBuildName,
    String? xcconfigBuildNumber,
    String? projectBuildName,
    String? projectBuildNumber,
  }) {
    final (shortVersion, shortSource) = _first([
      (_clean(buildName), VersionSource.flag),
      (_clean(pubspecBuildName), VersionSource.pubspec),
      (_clean(xcconfigBuildName), VersionSource.xcconfig),
      (_clean(projectBuildName), VersionSource.projectFile),
      (IosBundleVersions.fallback.shortVersion, VersionSource.fallback),
    ]);
    final (bundleVersion, bundleSource) = _first([
      (_clean(buildNumber), VersionSource.flag),
      (_clean(pubspecBuildNumber), VersionSource.pubspec),
      (_clean(xcconfigBuildNumber), VersionSource.xcconfig),
      (_clean(projectBuildNumber), VersionSource.projectFile),
      (IosBundleVersions.fallback.bundleVersion, VersionSource.fallback),
    ]);
    return IosBundleVersions(
      shortVersion: shortVersion,
      bundleVersion: bundleVersion,
      shortVersionSource: shortSource,
      bundleVersionSource: bundleSource,
    );
  }

  Map<String, String> _readXcconfig(
    String projectRoot, {
    required List<String> baseConfigurationPaths,
    required String baseConfiguration,
    required String configuration,
    required String sdk,
  }) {
    try {
      if (baseConfigurationPaths.isNotEmpty) {
        return xcconfigs.readFilesSync(
          baseConfigurationPaths,
          configuration: configuration,
          sdk: sdk,
        );
      }
      final fallback = _fallbackXcconfigPath(projectRoot, baseConfiguration);
      if (fallback == null) return const {};
      return xcconfigs.readFilesSync(
        [fallback],
        configuration: configuration,
        sdk: sdk,
      );
    } on FormatException {
      return const {};
    } on FileSystemException {
      return const {};
    }
  }

  /// Fallback xcconfig when `project.pbxproj` declares no
  /// `baseConfigurationReference`: `$baseConfiguration.xcconfig`, then
  /// `Release.xcconfig` for `Profile` (matching Flutter's project template),
  /// then `Generated.xcconfig`.
  String? _fallbackXcconfigPath(String projectRoot, String baseConfiguration) {
    final paths = xcconfigs.paths;
    final directory = paths.join(projectRoot, 'ios', 'Flutter');
    final candidates = [
      paths.join(directory, '$baseConfiguration.xcconfig'),
      if (baseConfiguration == 'Profile')
        paths.join(directory, 'Release.xcconfig'),
      paths.join(directory, 'Generated.xcconfig'),
    ];
    for (final candidate in candidates) {
      if (fileSystem.file(candidate).existsSync()) return candidate;
    }
    return null;
  }

  static PbxObject? _applicationTarget(PbxProject project) {
    PbxObject? fallback;
    for (final target in project.nativeTargets) {
      if (target.string('productType') !=
          'com.apple.product-type.application') {
        continue;
      }
      if (target.string('name') == 'Runner') return target;
      fallback ??= target;
    }
    return fallback;
  }

  static (String, VersionSource) _first(
    List<(String?, VersionSource)> candidates,
  ) {
    for (final (value, source) in candidates) {
      if (value != null) return (value, source);
    }
    throw StateError('the fallback candidate is always present');
  }

  /// Prefer an explicit Xcode version key (`MARKETING_VERSION` /
  /// `CURRENT_PROJECT_VERSION`) over Flutter's generated key so a stale
  /// `Generated.xcconfig` include cannot override an authored xcconfig value,
  /// cleaning each candidate before falling back.
  static String? _xcconfigValue(
    Map<String, String> xcconfig,
    String primaryKey,
    String fallbackKey,
  ) => _clean(xcconfig[primaryKey]) ?? _clean(xcconfig[fallbackKey]);

  static String? _setting(Map<String, Object?> settings, String key) {
    final value = settings[key];
    if (value is! String) return null;
    return _clean(value);
  }

  /// A usable version value: non-empty and without an unresolved `$(VAR)`.
  static String? _clean(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty || trimmed.contains(r'$')) {
      return null;
    }
    return trimmed;
  }

  /// Read `CFBundleShortVersionString`/`CFBundleVersion` straight out of a
  /// built `Info.plist`, used to make an extension match its host exactly.
  IosBundleVersions? fromBuiltPlist(String plistPath) {
    final file = fileSystem.file(plistPath);
    if (!file.existsSync()) return null;
    final xml = file.readAsStringSync();

    final short = _plistString(xml, 'CFBundleShortVersionString');
    final bundle = _plistString(xml, 'CFBundleVersion');
    if (short == null || bundle == null) return null;
    return IosBundleVersions(shortVersion: short, bundleVersion: bundle);
  }

  static String? _plistString(String xml, String key) {
    final match = RegExp(
      '<key>${RegExp.escape(key)}</key>\\s*<string>([^<]*)</string>',
    ).firstMatch(xml);
    final value = match?.group(1)?.trim();
    if (value == null || value.isEmpty || value.contains(r'$')) return null;
    return value;
  }
}
