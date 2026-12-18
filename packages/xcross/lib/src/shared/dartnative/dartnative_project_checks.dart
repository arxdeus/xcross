// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/cli/basic/doctor_models.dart';
import 'package:xcross/src/shared/dartnative/dartnative_pods.dart';
import 'package:xcross/src/shared/dartnative/dartnative_project_resolver.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';

@internal
Future<List<DoctorCheck>> dartNativeProjectChecks<
  T extends PlatformHostInterface
>(FlutterBuildRuntime<T> runtime, String projectRoot) async {
  final fs = runtime.host.fileSystem;
  final paths = runtime.host.paths.context;
  if (!fs.file(paths.join(projectRoot, 'pubspec.yaml')).existsSync()) {
    return const [
      DoctorCheck.warning(
        'Project',
        'No pubspec.yaml in the current directory.',
      ),
    ];
  }
  try {
    final pubspec = runtime.pubspecs.loadSync(
      projectRoot,
      assetSection: 'dartnative',
    );
    if (!isDartNativeProject(pubspec.directDependencies)) {
      return const [
        DoctorCheck.failure(
          'Project',
          'Expected a direct dartnative dependency in pubspec.yaml.',
        ),
      ];
    }
  } on Object {
    // Parser exceptions can include excerpts from project files.
    return const [
      DoctorCheck.failure(
        'Project',
        'Check pubspec.yaml and pubspec.lock for invalid content.',
      ),
    ];
  }
  final checks = [
    const DoctorCheck.success('Project', 'Found DartNative project'),
    if (fs.file(paths.join(projectRoot, 'lib', 'main.dart')).existsSync())
      const DoctorCheck.success('Entrypoint', 'Found lib/main.dart')
    else
      const DoctorCheck.warning(
        'Entrypoint',
        'No lib/main.dart. Use --target to select a custom entry point.',
      ),
    if (fs.file(paths.join(projectRoot, 'ios', 'Podfile')).existsSync())
      const DoctorCheck.success('Podfile', 'Found ios/Podfile')
    else
      const DoctorCheck.failure(
        'Podfile',
        'Restore ios/Podfile from `dn create`.',
      ),
  ];
  try {
    final config = await runtime.packageConfigs.find(projectRoot);
    if (config == null) {
      checks.add(
        const DoctorCheck.warning(
          'Packages',
          'No package_config.json. Run `dn pub get`.',
        ),
      );
      return checks;
    }
    checks.add(DoctorCheck.success('Packages', 'Resolved', path: config));
  } on Object {
    checks.add(
      const DoctorCheck.failure(
        'Packages',
        'Cannot read package_config.json. Run `dn pub get`.',
      ),
    );
    return checks;
  }
  try {
    await requireDartNativeBinding(fs, projectRoot);
    checks.add(
      const DoctorCheck.success('iOS binding', 'Found dartnative_ios'),
    );
  } on Object {
    checks.add(
      const DoctorCheck.failure(
        'iOS binding',
        'Missing or stale dartnative_ios binding. Check pubspec.yaml for dartnative_ios and run `dn pub get`.',
      ),
    );
  }
  return checks;
}
