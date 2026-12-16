// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/dart_ios/build_model.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:yaml/yaml.dart';

/// The SDK injects packages outside pubspec.lock, so inspect direct dependencies.
@internal
bool isDartNativeProject(
  HostFileSystemInterface fs,
  p.Context paths,
  String root,
) {
  final yaml = fs.file(paths.join(root, 'pubspec.yaml'));
  if (!yaml.existsSync()) return false;
  final Object? doc = loadYaml(yaml.readAsStringSync());
  final dependencies = doc is YamlMap ? doc['dependencies'] : null;
  return dependencies is YamlMap && dependencies.containsKey('dartnative');
}

/// The two SDKs can be installed together. In particular, never infer the
/// DartNative SDK from `flutter` on PATH, FLUTTER_ROOT or a Flutter pin.
@internal
final class DartNativeProjectResolver<T extends PlatformHostInterface> {
  Future<DartIosBuildContext<T>> resolve(DartIosBuildRequest<T> request) async {
    final runtime = request.runtime;
    final runner = runtime.runner;
    final paths = runtime.host.paths.context;
    final fs = runtime.host.fileSystem;
    final project = request.projectRoot;
    if (!request.pubspec.directDependencies.contains('dartnative')) {
      throw FlutterBuildError(
        'Expected a DartNative app with a dartnative dependency in pubspec.yaml.',
      );
    }
    if (!fs.file(paths.join(project, 'ios', 'Podfile')).existsSync()) {
      throw FlutterBuildError(
        'DartNative needs the ios/Podfile from `dn create` to link the iOS bindings.',
      );
    }
    final configured = runner.environmentValue(
      runner.effectiveEnvironment,
      'DN_ROOT',
    );
    final String root;
    if (configured != null && configured.isNotEmpty) {
      root = paths.normalize(paths.absolute(configured));
    } else {
      final executable = await runner.which('dn');
      if (executable == null) {
        throw FlutterBuildError(
          'DartNative SDK not found. Put dn on PATH or set DN_ROOT to the SDK directory.',
        );
      }
      root = await runtime.sdkHostPolicy.rootFromExecutable(executable, runner);
    }
    final dn = paths.join(
      root,
      'bin',
      runner.hostExecutableName('dn', extension: '.bat'),
    );
    if (!fs.file(dn).existsSync()) {
      throw FlutterBuildError(
        'DartNative launcher missing at $dn. Set DN_ROOT to the DartNative SDK directory.',
      );
    }
    if (!fs.directory(paths.join(root, 'bin', 'internal')).existsSync() &&
        !fs.directory(paths.join(root, 'bin', 'cache')).existsSync()) {
      throw FlutterBuildError(
        'Invalid DartNative SDK at $root. Set DN_ROOT to the SDK directory.',
      );
    }
    runner.log.logTrace('DartNative SDK: $root');
    if (request.options.pub) {
      await runner.log.logStep(
        'Resolving DartNative dependencies',
        () => runner.runChecked(
          dn,
          const ['pub', 'get'],
          workingDirectory: project,
          inheritStdio: runner.log.isVerbose,
          label: 'dn pub get',
        ),
      );
    }
    if (await runtime.packageConfigs.find(project) == null) {
      throw FlutterBuildError(
        'Missing package_config.json. Run `dn pub get` in $project.',
      );
    }
    return DartIosBuildContext(request: request, flutterRoot: root);
  }
}
