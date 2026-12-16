// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/cli/flutter_build_command.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';

@internal
final class DartNativeCommand<T extends PlatformHostInterface>
    extends Command<void> {
  DartNativeCommand(XcrossRuntime<T> runtime, Pymd pymd) {
    addSubcommand(FlutterBuildCommand(runtime, pymd, dartNative: true));
  }

  @override
  String get name => 'dartnative';

  @override
  String get description => 'Build DartNative iOS apps without Xcode.';
}
