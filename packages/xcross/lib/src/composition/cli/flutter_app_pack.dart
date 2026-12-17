// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/flutter/build/flutter_pack_operation.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/models/pack_result.dart';

@internal
mixin FlutterAppPack<T extends PlatformHostInterface> {
  Future<PackResult> packApp(
    FlutterBuildRuntime<T> buildRuntime,
    String projectRoot,
    FlutterBuildOptions buildOptions,
  ) => FlutterPackOperation.pack(
    runtime: buildRuntime,
    projectRoot: projectRoot,
    options: buildOptions,
  );
}
