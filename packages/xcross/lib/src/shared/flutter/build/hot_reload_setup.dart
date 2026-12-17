// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/flutter/build/ios_engine_cache.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/hot_reload_config.dart';

/// Groups hot-reload configuration setup.
@internal
abstract final class HotReloadSetup {
  /// Resolve the paths a persistent `frontend_server` needs for hot reload.
  /// [dartDefines] must be the debug build's complete defines
  /// (`PackResult.dartDefines`).
  ///
  /// Returns null (with a warning) if a required artifact is missing —
  /// callers then launch without hot reload.
  static Future<HotReloadConfig?>
  buildHotReloadConfig<T extends PlatformHostInterface>({
    required FlutterBuildRuntime<T> runtime,
    required String projectRoot,
    required String target,
    required List<String> dartDefines,
    bool verbose = false,
  }) async {
    final paths = runtime.host.paths.context;
    final flutterRoot = await runtime.resolveFlutterRoot(
      projectRoot: projectRoot,
    );
    final intermediates = runtime.policy.buildDirectory(
      projectRoot,
      FlutterBuildMode.debug.intermediatesDirectory,
    );
    final config = await forEngine(
      runtime: runtime,
      engineCache: runtime.engineCache(flutterRoot),
      projectRoot: projectRoot,
      target: target,
      dartDefines: dartDefines,
      intermediates: intermediates,
      warmDill: paths.join(intermediates, '.kernel', 'app.dill'),
      verbose: verbose,
    );
    return config;
  }

  /// Use the same compiler, platform and project as the installed app.
  static Future<HotReloadConfig?> forEngine<T extends PlatformHostInterface>({
    required FlutterBuildRuntime<T> runtime,
    required IosEngineCache<T> engineCache,
    required String projectRoot,
    required String target,
    required List<String> dartDefines,
    required String intermediates,
    String? warmDill,
    List<String> frontendOptions = const [],
    bool verbose = false,
  }) async {
    final paths = runtime.host.paths.context;
    final frontendServer = engineCache.frontendServer;
    final frontendServerExists = runtime.host.fileSystem
        .file(frontendServer)
        .existsSync();
    if (!frontendServerExists) {
      runtime.runner.log.logWarn(
        'frontend_server snapshot missing at $frontendServer; '
        'hot reload disabled.',
      );
      return null;
    }

    final sdkRoot = engineCache.patchedSdkRoot;
    final packageConfig = await runtime.packageConfigs.require(projectRoot);
    final entrypoint = paths.isAbsolute(target)
        ? target
        : paths.join(projectRoot, target);

    // frontend_server is AOT (dartaotruntime) or a kernel snapshot (dart).
    final dartSdkBin = paths.join(
      engineCache.flutterRoot,
      'bin',
      'cache',
      'dart-sdk',
      'bin',
    );
    final isAot = paths.basename(frontendServer).contains('_aot');
    final dart = paths.join(
      dartSdkBin,
      runtime.runner.hostExecutableName(isAot ? 'dartaotruntime' : 'dart'),
    );

    // Persistent dill output for incremental reloads.
    final outputDill = paths.join(intermediates, '.hotreload', 'app.dill');
    await runtime.host.fileSystem
        .directory(paths.dirname(outputDill))
        .create(recursive: true);

    return HotReloadConfig(
      dart: dart,
      frontendServer: frontendServer,
      sdkRoot: sdkRoot,
      packageConfig: packageConfig,
      entrypoint: entrypoint,
      projectRoot: projectRoot,
      outputDill: outputDill,
      dartDefines: dartDefines,
      frontendOptions: frontendOptions,
      warmDill: warmDill,
      verbose: verbose,
    );
  }
}
