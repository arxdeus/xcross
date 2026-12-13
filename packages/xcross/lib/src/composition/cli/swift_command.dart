// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/shared/network/device_sockets.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/cli/swift_build_command.dart';
import 'package:xcross/src/composition/cli/swift_install_command.dart';
import 'package:xcross/src/composition/cli/swift_run_command.dart';
import 'package:xcross/src/shared/cli/swift/swift_clean_command.dart';
import 'package:xcross/src/shared/cli/swift/swift_new_command.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';

/// `xcross swift`: parent command grouping `build`, `run`, `install`, `new`,
/// `clean`, and `doctor`.
@internal
final class SwiftCommand<T extends PlatformHostInterface>
    extends Command<void> {
  SwiftCommand(
    XcrossRuntime<T> runtime,
    Pymd pymd,
    DeviceSockets sockets, {
    SwiftBuildCommand<T>? buildCommand,
    SwiftInstallCommand<T>? installCommand,
    SwiftRunCommand<T>? runCommand,
    SwiftNewCommand? newCommand,
    SwiftCleanCommand? cleanCommand,
    Command<void>? doctorCommand,
  }) {
    addSubcommand(buildCommand ?? SwiftBuildCommand(runtime, pymd));
    addSubcommand(installCommand ?? SwiftInstallCommand(runtime, pymd));
    addSubcommand(
      runCommand ?? SwiftRunCommand(runtime, pymd, sockets: sockets),
    );
    addSubcommand(
      newCommand ?? SwiftNewCommand(host: runtime.host, log: runtime.log),
    );
    addSubcommand(
      cleanCommand ??
          SwiftCleanCommand(
            host: runtime.host,
            log: runtime.log,
            projectRoot: runtime.host.paths.context.current,
          ),
    );
    if (doctorCommand != null) addSubcommand(doctorCommand);
  }

  @override
  String get name => 'swift';

  @override
  String get description =>
      'Create, build, run, and diagnose Swift and Xcode iOS apps without Xcode.';
}
