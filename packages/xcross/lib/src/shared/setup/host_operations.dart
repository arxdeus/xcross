// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';
import 'package:xcross/src/shared/cli/basic/doctor_host.dart';
import 'package:xcross/src/shared/sdk/swift_environment_host.dart';
import 'package:xcross/src/shared/sdk/swift_toolchain_host.dart';
import 'package:xcross/src/shared/setup/setup_script_host.dart';
import 'package:xcross/src/shared/update/update_host_policy.dart';

@internal
final class HostOperations {
  const HostOperations({
    required this.setupScript,
    required this.swiftToolchain,
    required this.swiftEnvironment,
    required this.doctor,
    required this.update,
    required this.normalizeExecutable,
    required this.acceptDartLauncher,
    required this.commandLineSpiller,
  });
  final SetupScriptHost setupScript;
  final SwiftToolchainHostInterface swiftToolchain;
  final SwiftEnvironmentHostInterface swiftEnvironment;
  final DoctorHost doctor;
  String get swiftInstallGuidance => swiftToolchain.installGuidance;
  (int, int)? get minimumSwift => swiftToolchain.minimumSwift;
  final UpdateHostPolicy update;
  final String Function(String) normalizeExecutable;
  final bool Function(String) acceptDartLauncher;
  final CommandLineSpiller commandLineSpiller;
}
