// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/xcrun/xcrun_operation.dart';

@internal
typedef NativeXcrunStart =
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      required ProcessStartMode mode,
    });

@internal
final class NativeMacXcrun implements XcrunOperation {
  const NativeMacXcrun(this.host, {NativeXcrunStart? start}) : _start = start;
  final MacOSHostInterface host;
  final NativeXcrunStart? _start;

  @override
  Future<int> run(List<String> arguments) async {
    final child = _start == null
        ? await host.processes.start(
            '/usr/bin/xcrun',
            arguments,
            environment: host.environment.values,
            includeParentEnvironment: false,
            mode: ProcessStartMode.inheritStdio,
          )
        : await _start(
            '/usr/bin/xcrun',
            arguments,
            mode: ProcessStartMode.inheritStdio,
          );
    final code = await child.exitCode;
    return code;
  }
}
