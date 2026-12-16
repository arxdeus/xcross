// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/flutter/build/ios_engine_cache.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';

/// DartNative artifacts cannot be mixed with stock Flutter artifacts even
/// when the SDKs share an upstream engine revision.
@internal
final class DartNativeSdk<T extends PlatformHostInterface> {
  DartNativeSdk(this.context);

  final FlutterBuildContext<T> context;

  late final IosEngineCache<T> engineCache = IosEngineCache(
    log: context.runtime.runner.log,
    downloader: context.runtime.downloader,
    targetPolicy: context.runtime.policy,
    hostTools: context.runtime.hostTools,
    flutterRoot: context.flutterRoot,
    mode: context.options.buildMode,
    sdkOnly: true,
    precacheHint: 'Run `dn precache --ios --force` with this SDK.',
  );

  Future<String> aotCompiler() {
    final locate = context.runtime.aotCompilers;
    if (locate == null) {
      throw FlutterBuildError(
        'No DartNative iOS AOT compiler locator configured.',
      );
    }
    return locate(
      flutterRoot: context.flutterRoot,
      engineDirectory: engineCache.engineDirectory,
      mode: engineCache.mode.genSnapshotMode!,
      sdkOnly: true,
    );
  }
}
