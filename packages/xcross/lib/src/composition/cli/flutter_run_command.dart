// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/cli/ios_app_run_command.dart';
import 'package:xcross/src/shared/flutter/build/flutter_pack_operation.dart';
import 'package:xcross/src/shared/flutter/build/hot_reload_setup.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/flutter/models/hot_reload_config.dart';
import 'package:xcross/src/shared/models/pack_result.dart';

/// `xcross flutter run` — build, sign, install, launch, and hot-reload a
/// Flutter app on a connected iOS 17+ device.
///
/// Debug builds (the default) launch with hot reload; `--profile` and
/// `--release` run ahead-of-time compiled code without it.
@internal
final class FlutterRunCommand<T extends PlatformHostInterface>
    extends IosAppRunCommand<T> {
  FlutterRunCommand(super.runtime, super.pymd, {required super.sockets});

  @visibleForTesting
  FlutterRunCommand.withSeams(
    super.runtime,
    super.pymd, {
    required super.sockets,
    required super.pack,
    super.runDevice,
    super.precheck,
    super.deviceOperation,
  }) : super.withSeams();

  static bool shouldUseCoreDevice(int? osMajor) =>
      osMajor == null || osMajor >= 17;

  @override
  String get description =>
      'Build, install, and run a Flutter iOS app on a device.';

  @override
  Future<PackResult> packApp(
    FlutterBuildRuntime<T> buildRuntime,
    String projectRoot,
    FlutterBuildOptions buildOptions,
  ) => FlutterPackOperation.pack(
    projectRoot: projectRoot,
    runtime: buildRuntime,
    options: buildOptions,
  );

  @override
  Future<HotReloadConfig?> hotReloadConfig(
    FlutterBuildRuntime<T> buildRuntime,
    PackResult pack,
    FlutterBuildOptions buildOptions, {
    required bool verbose,
  }) => HotReloadSetup.buildHotReloadConfig(
    projectRoot: runtime.host.paths.context.current,
    runtime: buildRuntime,
    target: buildOptions.target,
    dartDefines: pack.dartDefines,
    verbose: verbose,
  );
}
