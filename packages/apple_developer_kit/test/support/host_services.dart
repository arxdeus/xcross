// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:apple_developer_kit/composition/apple_host.dart';
import 'package:apple_developer_kit/host/shared/apple_host_services.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/macos/macos_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';

@internal
AppleHostServices get testHostServices {
  if (Platform.isWindows) {
    return testWindowsAppleHostServices(
      WindowsHost(currentDirectory: Directory.current.path),
      localeName: 'en_US',
    );
  }
  if (Platform.isMacOS) {
    return testMacOSAppleHostServices(
      MacOSHost(currentDirectory: Directory.current.path),
      localeName: 'en_US',
    );
  }
  return createLinuxAppleHostServices(
    LinuxHost(currentDirectory: Directory.current.path),
    localeName: 'en_US',
  );
}

@internal
AppleHostServices testMacOSAppleHostServices(
  MacOSHostInterface host, {
  required String localeName,
}) => createMacOSAppleHostServices(
  host,
  runner: ProcessRunner(
    host,
    log: Log(output: SilentLogOutput()),
    stdinStream: const Stream<List<int>>.empty(),
    stdoutSink: stdout,
    stderrSink: stderr,
  ),
  localeName: localeName,
);
@internal
AppleHostServices testWindowsAppleHostServices(
  WindowsHostInterface host, {
  required String localeName,
}) => createWindowsAppleHostServices(
  host,
  runner: ProcessRunner(
    host,
    log: Log(output: SilentLogOutput()),
    stdinStream: const Stream<List<int>>.empty(),
    stdoutSink: stdout,
    stderrSink: stderr,
  ),
  localeName: localeName,
);

@internal
final class SilentLogOutput implements LogOutput {
  @override
  bool get supportsAnsi => false;
  @override
  int get terminalColumns => 80;
  @override
  void stdout(String message) {}
  @override
  void stderr(String message) {}
  @override
  void write(String message) {}
}
