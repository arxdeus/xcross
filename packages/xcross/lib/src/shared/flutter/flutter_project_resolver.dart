// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/errors/build_error.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/flutter/project_flutter_sdk.dart';

@internal
final class FlutterProjectResolver<T extends PlatformHostInterface>
    implements FlutterResolveStep<T> {
  FlutterProjectResolver(this.runtime);
  final FlutterBuildRuntime<T> runtime;
  Future<String> resolveFlutterRoot({
    required String projectRoot,
    String? root,
  }) async {
    final configuration = runtime.resolution;
    final fileSystem = runtime.host.fileSystem;
    final selectedRoot = root ?? configuration.root;
    if (selectedRoot != null && selectedRoot.isNotEmpty) return selectedRoot;
    final environmentRoot = configuration.environmentRoot;
    if (environmentRoot != null && environmentRoot.isNotEmpty) {
      return environmentRoot;
    }
    if (!configuration.declarative) {
      final inherited = runtime.runner.environmentValue(
        runtime.runner.effectiveEnvironment,
        'FLUTTER_ROOT',
      );
      if (inherited != null && inherited.isNotEmpty) return inherited;
    }
    final pinned = projectFlutterSdk(fileSystem, projectRoot);
    if (pinned != null) return pinned;
    final flutter = configuration.tool;
    if (configuration.declarative && (flutter == null || flutter.isEmpty)) {
      throw FlutterBuildError(
        'Flutter SDK not configured. Set roots.flutterSdk (project settings xcross_project.yaml, the pubspec xcross: section, or the user config), environment FLUTTER_ROOT, or tools.flutter.',
      );
    }
    final located = flutter ?? await runtime.runner.locateTool('flutter');
    // The host policy can inspect symlinks for real SDKs, but must execute
    // shims via their original name (mise dispatches using argv[0]).
    final sdkRoot = await runtime.sdkHostPolicy.rootFromExecutable(
      located,
      runtime.runner,
    );
    return sdkRoot;
  }

  @override
  Future<FlutterBuildContext<T>> resolve(FlutterBuildRequest<T> request) async {
    if (!identical(runtime, request.runtime)) {
      throw ArgumentError('Flutter request and resolver must share a runtime');
    }
    request.options.validate(
      supportsPrecompiledModes: runtime.policy.supportsPrecompiledModes,
    );
    final root = await resolveFlutterRoot(projectRoot: request.projectRoot);
    runtime.runner.log.logTrace('Flutter SDK: $root');
    if (request.options.pub) {
      await runtime.runner.log.logStep('Resolving dependencies', () async {
        try {
          await runtime.runner.runChecked(
            runtime.host.paths.context.join(
              root,
              'bin',
              runtime.runner.hostExecutableName('flutter', extension: '.bat'),
            ),
            ['pub', 'get'],
            workingDirectory: request.projectRoot,
            inheritStdio: runtime.runner.log.isVerbose,
            label: 'flutter',
          );
        } on XcrossBuildError {
          if (await runtime.packageConfigs.find(request.projectRoot) != null) {
            runtime.runner.log.logWarn(
              'Ignoring flutter pub get error because package_config.json exists.',
            );
            return;
          }
          rethrow;
        }
      });
    } else {
      runtime.runner.log.logTrace('skipping flutter pub get (--no-pub)');
    }
    if (request.options.flavor != null) {
      runtime.runner.log.logTrace(
        'building flavor "${request.options.flavor}"',
      );
    }
    final context = FlutterBuildContext(request: request, flutterRoot: root);
    runtime.runner.log.logTrace(
      'iOS deployment target: ${context.deploymentTarget.version}',
    );
    return context;
  }
}
