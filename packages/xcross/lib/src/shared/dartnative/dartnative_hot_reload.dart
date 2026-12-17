// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/flutter/build/hot_reload_setup.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/hot_reload_config.dart';
import 'package:xcross/src/shared/models/pack_result.dart';

@internal
Future<HotReloadConfig?> dartNativeHotReload<T extends PlatformHostInterface>({
  required FlutterBuildRuntime<T> runtime,
  required PackResult pack,
  required String target,
  required bool verbose,
}) {
  final root = pack.projectRoot;
  final sdk = pack.sdkRoot;
  if (root == null || sdk == null) {
    throw FlutterBuildError(
      'DartNative reload needs the build SDK and project.',
    );
  }
  final paths = runtime.host.paths.context;
  final fs = runtime.host.fileSystem;
  final engine = runtime.engineCache(sdk, sdkOnly: true);
  final platform = paths.join(
    root,
    '.dart_tool',
    'dn_platform',
    engine.mode.patchedSdk,
    'platform_strong.dill',
  );
  final assets = paths.join(
    pack.appPath,
    'Frameworks',
    'App.framework',
    'flutter_assets',
  );
  final nativeAssets = paths.join(assets, 'NativeAssetsManifest.json');
  return HotReloadSetup.forEngine(
    runtime: runtime,
    engineCache: engine,
    projectRoot: root,
    target: target,
    dartDefines: pack.dartDefines,
    verbose: verbose,
    intermediates: runtime.policy.buildDirectory(
      root,
      'xcross-dartnative-debug',
    ),
    // Prime the compiler from the kernel just packaged by dn, not a stale
    // intermediate or a second compilation of the SDK's header stubs.
    warmDill: paths.join(assets, 'kernel_blob.bin'),
    frontendOptions: [
      '--link-platform',
      '--experimental-emit-debug-metadata',
      '--enable-experiment=alternative-invalidation-strategy',
      // SDKs with compiled plugins layer them on top of the base platform.
      if (fs.file(platform).existsSync()) ...[
        '--platform',
        paths.toUri(platform).toString(),
      ],
      if (fs.file(nativeAssets).existsSync()) ...[
        '--native-assets',
        paths.toUri(nativeAssets).toString(),
      ],
    ],
  );
}
