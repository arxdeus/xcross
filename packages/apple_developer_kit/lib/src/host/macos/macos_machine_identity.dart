// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:apple_developer_kit/host/shared/apple_host_services.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:meta/meta.dart';

@internal
final class MacOSMachineIdentity implements MachineIdentityProvider {
  MacOSMachineIdentity(this.run);

  final Future<CapturedProcess> Function(
    String executable,
    List<String> arguments,
  )
  run;

  @override
  Future<String> read() async {
    try {
      final result = await run('/usr/sbin/ioreg', const [
        '-rd1',
        '-c',
        'IOPlatformExpertDevice',
      ]);
      if (result.exitCode != 0) return '';
      return RegExp(
            r'"IOPlatformUUID"\s*=\s*"([^"]+)"',
          ).firstMatch(result.stdout)?[1] ??
          '';
    } on Object {
      return '';
    }
  }
}
