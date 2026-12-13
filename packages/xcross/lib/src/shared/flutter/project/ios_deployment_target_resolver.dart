// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/shared/ios_build_platform.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/apple/build_settings/xcconfig.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/flutter/build/ios_plugins.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/manifest_lexer.dart';

@internal
final class IosDeploymentTargetResolver {
  IosDeploymentTargetResolver(this.fileSystem, this.paths);

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  static final _deploymentTargetPattern = RegExp(
    r'''^\s*IPHONEOS_DEPLOYMENT_TARGET\s*=\s*(["']?)(.*?)\1;\s*$''',
    multiLine: true,
  );

  static final _minimumOsPattern = RegExp(
    r'<key>MinimumOSVersion</key>\s*<string>([^<]*)</string>',
  );

  static final _versionPattern = RegExp(r'^\d+(?:\.\d+)*$');

  IosDeploymentTarget resolve(
    String projectRoot, {
    required IosBuildPlatformInterface platform,
    String? flavor,
    String baseConfiguration = 'Release',
  }) {
    final project =
        _deploymentTargetFromPbxproj(
          projectRoot,
          baseConfiguration,
          flavor,
          platform.sdkName,
        ) ??
        _minimumOsVersionFromPlist(projectRoot) ??
        IosDeploymentTarget.fallbackVersion;
    return IosDeploymentTarget(
      _highest([project, ..._pluginPackageFloors(projectRoot)]),
      platform: platform,
    );
  }

  Iterable<String> _pluginPackageFloors(String projectRoot) sync* {
    for (final plugin in PluginDiscovery(
      fileSystem,
    ).discoverSync(projectRoot)) {
      final manifest = fileSystem.file(plugin.swiftPackageManifest);
      if (!manifest.existsSync()) continue;
      for (final version in SwiftPmManifestLexer.iosPlatformVersions(
        manifest.readAsStringSync(),
      )) {
        if (_normalize(version) case final String floor) yield floor;
      }
    }
  }

  static String _highest(List<String> versions) => versions.reduce(
    (highest, candidate) =>
        _compareVersions(candidate, highest) > 0 ? candidate : highest,
  );

  String? _deploymentTargetFromPbxproj(
    String projectRoot,
    String baseConfiguration,
    String? flavor,
    String sdk,
  ) {
    final parsed = PbxProjectReader(
      fileSystem,
      paths,
    ).findParsedPbxprojIn(paths.join(projectRoot, 'ios'));
    if (parsed == null) return null;
    final project = parsed.project;
    if (project == null) {
      final runner = fileSystem.file(
        paths.join(projectRoot, 'ios', 'Runner.xcodeproj', 'project.pbxproj'),
      );
      return _fromFragment(
        runner.existsSync() ? runner : fileSystem.file(parsed.path),
      );
    }
    final target =
        project.nativeTargets
            .where((t) => t.string('name') == 'Runner')
            .firstOrNull ??
        project.applicationTarget;
    if (target == null) return null;
    final configurations =
        project
            .object(target.string('buildConfigurationList'))
            ?.stringList('buildConfigurations') ??
        const <String>[];
    final flavored = project.configurationName(baseConfiguration, flavor);
    final preferred =
        configurations.any(
          (id) => project.object(id)?.string('name') == flavored,
        )
        ? flavored
        : baseConfiguration;
    final layers = project.configurationLayers(
      target,
      preferredConfiguration: preferred,
      paths: paths,
    );
    final configuration = layers.last.name ?? layers.first.name ?? preferred;
    var settings = <String, String>{
      'CONFIGURATION': configuration,
      'SRCROOT': project.projectDirectory,
      'PROJECT_DIR': project.projectDirectory,
      'PLATFORM_NAME': sdk,
    };
    XcconfigEvaluation evaluation() => XcconfigEvaluation(
      configuration: configuration,
      sdk: sdk,
      arch: 'arm64',
      defaults: settings,
      overrides: const {},
      bindEagerly: false,
      strict: false,
    );
    for (final layer in layers) {
      if (layer.xcconfig case final path?) {
        final file = evaluation();
        try {
          XcconfigFileReader(
            file,
            fileSystem,
            paths,
          ).readSync(path, optional: true);
        } on Exception catch (error) {
          if (error is! FormatException && error is! FileSystemException) {
            rethrow;
          }
        }
        settings = file.assigned();
      }
      final inline = evaluation();
      for (final MapEntry(:key, :value) in layer.settings.entries) {
        if (value is! String) continue;
        try {
          inline.apply('$key = $value');
        } on FormatException {
          continue;
        }
      }
      settings = inline.assigned();
    }
    try {
      final raw = settings['IPHONEOS_DEPLOYMENT_TARGET'] ?? '';
      return _normalize(
        expandBuildSettings(raw, settings, preserveUnknown: true),
      );
    } on FormatException {
      return null;
    }
  }

  String? _fromFragment(File pbxproj) {
    String? highest;
    for (final match in _deploymentTargetPattern.allMatches(
      pbxproj.readAsStringSync(),
    )) {
      final candidate = _normalize(match.group(2));
      if (candidate == null) continue;
      if (highest == null || _compareVersions(candidate, highest) > 0) {
        highest = candidate;
      }
    }
    return highest;
  }

  String? _minimumOsVersionFromPlist(String projectRoot) {
    final file = fileSystem.file(
      paths.join(projectRoot, 'ios', 'Flutter', 'AppFrameworkInfo.plist'),
    );
    if (!file.existsSync()) return null;
    final match = _minimumOsPattern.firstMatch(file.readAsStringSync());
    return _normalize(match?.group(1));
  }

  static String? _normalize(String? value) {
    final candidate = value?.trim();
    if (candidate == null || !_versionPattern.hasMatch(candidate)) return null;
    return candidate;
  }

  static int _compareVersions(String left, String right) {
    final leftParts = left.split('.').map(int.parse).toList();
    final rightParts = right.split('.').map(int.parse).toList();
    final length = leftParts.length > rightParts.length
        ? leftParts.length
        : rightParts.length;

    for (var index = 0; index < length; index += 1) {
      final leftPart = index < leftParts.length ? leftParts[index] : 0;
      final rightPart = index < rightParts.length ? rightParts[index] : 0;
      if (leftPart != rightPart) return leftPart.compareTo(rightPart);
    }
    return 0;
  }
}
