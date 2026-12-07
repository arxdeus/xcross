// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/network/device_sockets.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:dart_mobile_device/target/iphone/tunnel/pymd_tunnel_availability.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/cli/flutter_build_command.dart';
import 'package:xcross/src/composition/cli/flutter_install_command.dart';
import 'package:xcross/src/composition/cli/flutter_run_command.dart';
import 'package:xcross/src/composition/flutter/ios_gen_snapshot.dart';
import 'package:xcross/src/composition/ios_target.dart';
import 'package:xcross/src/shared/cli/flutter/subcommands/dap_command.dart';
import 'package:xcross/src/shared/cli/flutter/subcommands/flutter_clean_command.dart';
import 'package:xcross/src/shared/cli/flutter/subcommands/flutter_precache_command.dart';
import 'package:xcross/src/shared/flutter/gen_snapshot/ios_gen_snapshot_resolver.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';

/// `xcross flutter`: parent command grouping `build`, `install`, `run`,
/// `doctor`, `clean`, and hidden `dap`.
@internal
final class FlutterCommand<T extends PlatformHostInterface>
    extends Command<void> {
  FlutterCommand(
    XcrossRuntime<T> runtime,
    Pymd pymd,
    DeviceSockets sockets, {
    Command<void>? doctorCommand,
  }) {
    addSubcommand(FlutterBuildCommand(runtime, pymd));
    addSubcommand(FlutterInstallCommand(runtime, pymd));
    addSubcommand(FlutterRunCommand(runtime, pymd, sockets: sockets));
    if (doctorCommand != null) addSubcommand(doctorCommand);
    addSubcommand(_precache(runtime));
    addSubcommand(
      FlutterCleanCommand(
        log: runtime.log,
        projectRoot: runtime.host.paths.context.current,
        policies: composeFlutterTargetPolicies(runtime.host),
        environment: runtime.runner.effectiveEnvironment,
      ),
    );
    addSubcommand(
      DapCommand(
        runtime,
        tunnelAvailability: PymdTunnelAvailability(
          localHttp: runtime.localHttp,
        ),
      ),
    );
  }

  @override
  String get name => 'flutter';

  static FlutterPrecacheCommand _precache<T extends PlatformHostInterface>(
    XcrossRuntime<T> runtime,
  ) {
    final flutterRuntime = composePhysicalFeatures(runtime).flutterRuntime;
    final resolver = composeIosGenSnapshotResolver(
      runner: runtime.runner,
      downloader: runtime.downloader,
      createHttpClient: runtime.createHttpClient,
      config: runtime.config,
    );
    return FlutterPrecacheCommand(
      log: runtime.log,
      resolveFlutterRoot: () => flutterRuntime.resolveFlutterRoot(
        projectRoot: runtime.host.paths.context.current,
      ),
      precacheEngine: ({required flutterRoot, required mode}) => flutterRuntime
          .engineCache(flutterRoot, mode: mode)
          .ensureArtifactsAvailable(),
      precacheCompiler: ({required flutterRoot, required mode}) async {
        final resolved = await resolver.resolve(
          flutterRoot: flutterRoot,
          engineDirectory: flutterRuntime
              .engineCache(flutterRoot, mode: FlutterBuildMode.of(mode))
              .engineDirectory,
          mode: mode,
        );
        return (
          executable: resolved.executable,
          source: switch (resolved.source) {
            IosGenSnapshotSource.flutterSdk =>
              'shipped with the Flutter engine',
            IosGenSnapshotSource.cache => 'already cached',
            IosGenSnapshotSource.pinned => 'pinned in xcross config',
            IosGenSnapshotSource.download => 'downloaded',
          },
        );
      },
    );
  }

  @override
  String get description =>
      'Build, run, and diagnose Flutter iOS apps without Xcode.';
}
