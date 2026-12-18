// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/dart_ios/build_model.dart';
import 'package:xcross/src/shared/flutter/build/ios_engine_cache.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';

/// The SDK injects packages outside pubspec.lock, so inspect direct dependencies.
@internal
bool isDartNativeProject(Set<String> dependencies) =>
    dependencies.contains('dartnative');

@internal
String dartNativeLauncher<T extends PlatformHostInterface>(
  FlutterBuildRuntime<T> runtime,
  String root,
) => runtime.host.paths.context.join(
  root,
  'bin',
  runtime.runner.hostExecutableName('dn', extension: '.bat'),
);

/// The two SDKs can be installed together. In particular, never infer the
/// DartNative SDK from `flutter` on PATH, FLUTTER_ROOT or a Flutter pin.
@internal
Future<String> resolveDartNativeRoot<T extends PlatformHostInterface>(
  FlutterBuildRuntime<T> runtime,
) async {
  final runner = runtime.runner;
  final paths = runtime.host.paths.context;
  final fs = runtime.host.fileSystem;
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
  final dn = dartNativeLauncher(runtime, root);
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
  return root;
}

/// Never mix the SDK's precompiled Dart libraries with stock artifacts.
@internal
IosEngineCache<T> dartNativeEngine<T extends PlatformHostInterface>(
  FlutterBuildRuntime<T> runtime,
  String root,
  FlutterBuildMode mode,
) => runtime.engineCache(
  root,
  mode: mode,
  sdkOnly: true,
  precacheHint: 'Run `dn precache --ios --universal --force` with this SDK.',
);

@internal
final class DartNativeProjectResolver<T extends PlatformHostInterface> {
  Future<DartIosBuildContext<T>> resolve(DartIosBuildRequest<T> request) async {
    final runtime = request.runtime;
    final runner = runtime.runner;
    final paths = runtime.host.paths.context;
    final fs = runtime.host.fileSystem;
    final project = request.projectRoot;
    if (!isDartNativeProject(request.pubspec.directDependencies)) {
      throw FlutterBuildError(
        'Expected a DartNative app with a dartnative dependency in pubspec.yaml.',
      );
    }
    if (!fs.file(paths.join(project, 'ios', 'Podfile')).existsSync()) {
      throw FlutterBuildError(
        'DartNative needs the ios/Podfile from `dn create` to link the iOS bindings.',
      );
    }
    final root = await resolveDartNativeRoot(runtime);
    if (request.options.pub) {
      await runner.log.logStep(
        'Resolving DartNative dependencies',
        () => runner.runChecked(
          dartNativeLauncher(runtime, root),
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
    return DartIosBuildContext(
      request: request,
      flutterRoot: root,
      defineVersions: request.versions,
    );
  }
}
