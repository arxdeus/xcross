// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build_settings/xcconfig.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';

@internal
Map<String, String> runnerBuildSettings({
  required PbxProject project,
  required PbxObject target,
  required HostFileSystemInterface fileSystem,
  required p.Context paths,
  required String baseConfiguration,
  required String? flavor,
  required String sdk,
}) {
  final configurations =
      project
          .object(target.string('buildConfigurationList'))
          ?.stringList('buildConfigurations') ??
      const <String>[];
  final flavored = project.configurationName(baseConfiguration, flavor);
  final preferred =
      configurations.any((id) => project.object(id)?.string('name') == flavored)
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
      final raw = value is List && key == 'OTHER_LDFLAGS'
          ? value.whereType<String>().join(' ')
          : value;
      if (raw is! String) continue;
      try {
        inline.apply('$key = $raw');
      } on FormatException {
        continue;
      }
    }
    settings = inline.assigned();
  }
  return settings;
}
