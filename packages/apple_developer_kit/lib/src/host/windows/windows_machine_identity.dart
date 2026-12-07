// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:apple_developer_kit/host/shared/apple_host_services.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:meta/meta.dart';

@internal
final class WindowsMachineIdentity implements MachineIdentityProvider {
  WindowsMachineIdentity(this.run, this.locate);

  final Future<CapturedProcess> Function(
    String executable,
    List<String> arguments,
  )
  run;
  final Future<String> Function(String name) locate;

  @override
  Future<String> read() async {
    try {
      final result = await run(await locate('reg'), const [
        'query',
        r'HKLM\SOFTWARE\Microsoft\Cryptography',
        '/v',
        'MachineGuid',
      ]);
      if (result.exitCode != 0) return '';
      return RegExp(r'MachineGuid\s+REG_SZ\s+(\S+)')
              .firstMatch(result.stdout)?[1] ??
          '';
    } on Object {
      return '';
    }
  }
}
