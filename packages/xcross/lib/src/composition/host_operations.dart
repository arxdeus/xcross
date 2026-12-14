// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/host/linux/sdk/linux_swift_toolchain_host.dart';
import 'package:xcross/src/host/linux/update/linux_update_policy.dart';
import 'package:xcross/src/host/macos/cli/macos_doctor_host.dart';
import 'package:xcross/src/host/macos/sdk/macos_swift_toolchain_host.dart';
import 'package:xcross/src/host/macos/update/macos_update_policy.dart';
import 'package:xcross/src/host/shared/cli/default_doctor_host.dart';
import 'package:xcross/src/host/shared/sdk/inherited_swift_environment.dart';
import 'package:xcross/src/host/shared/setup/posix_setup_script.dart';
import 'package:xcross/src/host/shared/update/posix_dart_launcher.dart';
import 'package:xcross/src/host/windows/apple/windows_command_line_spiller.dart';
import 'package:xcross/src/host/windows/sdk/windows_swift_environment.dart';
import 'package:xcross/src/host/windows/sdk/windows_swift_toolchain_host.dart';
import 'package:xcross/src/host/windows/setup/windows_setup_script.dart';
import 'package:xcross/src/host/windows/update/windows_update_policy.dart';
import 'package:xcross/src/host/windows/xcrun/windows_executable.dart';
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';
import 'package:xcross/src/shared/setup/host_operations.dart';

@internal
HostOperations windowsHostOperations(
  WindowsHostInterface host,
  ProcessRunner runner,
  HostPrivilegesInterface privileges,
) {
  const executable = WindowsExecutable();
  return HostOperations(
    setupScript: WindowsSetupScript(host, runner),
    swiftToolchain: const WindowsSwiftToolchainHost(),
    swiftEnvironment: WindowsSwiftEnvironment(runner),
    doctor: const DefaultDoctorHost(),
    update: WindowsUpdatePolicy(host, privileges),
    normalizeExecutable: executable.normalize,
    acceptDartLauncher: executable.acceptDartLauncher,
    commandLineSpiller: WindowsCommandLineSpiller(host),
  );
}

@internal
HostOperations linuxHostOperations(
  LinuxHostInterface host,
  ProcessRunner runner,
  HostPrivilegesInterface privileges,
) {
  final launcher = PosixDartLauncher();
  return HostOperations(
    setupScript: PosixSetupScript(host),
    swiftToolchain: const LinuxSwiftToolchainHost(),
    swiftEnvironment: const InheritedSwiftEnvironment(),
    doctor: const DefaultDoctorHost(),
    update: LinuxUpdatePolicy(host, runner, privileges),
    normalizeExecutable: launcher.normalizeExecutable,
    acceptDartLauncher: launcher.accept,
    commandLineSpiller: const PassthroughCommandLineSpiller(),
  );
}

@internal
HostOperations macOSHostOperations(
  MacOSHostInterface host,
  ProcessRunner runner,
  HostPrivilegesInterface privileges,
) {
  final launcher = PosixDartLauncher();
  return HostOperations(
    setupScript: PosixSetupScript(host),
    swiftToolchain: const MacOSSwiftToolchainHost(),
    swiftEnvironment: const InheritedSwiftEnvironment(),
    doctor: const MacOSDoctorHost(),
    update: MacOSUpdatePolicy(host, runner, privileges),
    normalizeExecutable: launcher.normalizeExecutable,
    acceptDartLauncher: launcher.accept,
    commandLineSpiller: const PassthroughCommandLineSpiller(),
  );
}
