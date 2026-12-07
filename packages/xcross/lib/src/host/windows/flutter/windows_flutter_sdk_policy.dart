// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/host/shared/flutter/flutter_root_probe.dart';
import 'package:xcross/src/host/shared/flutter/flutter_sdk_host_policy.dart';

@internal
final class WindowsFlutterSdkPolicy<T extends WindowsHostInterface>
    implements FlutterSdkHostPolicy<T> {
  @override
  Future<String> rootFromExecutable(
    String executable,
    ProcessRunner<T> runner,
  ) => flutterRootFromExecutable(executable, runner);
}
