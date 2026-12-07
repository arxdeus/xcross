// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/src/host/linux/linux_permissions.dart';
import 'package:cli_kit/src/host/macos/macos_permissions.dart';
import 'package:test/test.dart';

void main() {
  test('native permission adapters preserve modes without shell tools', () {
    final calls = <(String, String)>[];
    void chmod(String path, String mode) => calls.add((path, mode));
    final adapters = <HostPermissionsInterface>[
      LinuxPermissions(chmod: chmod),
      MacOSPermissions(chmod: chmod),
    ];
    for (final adapter in adapters) {
      adapter.setPermissions('/injected/file', 0x1ed);
      adapter.setPermissions('/injected/file', 0x9ed);
    }
    expect(calls, [
      ('/injected/file', '0755'),
      ('/injected/file', '4755'),
      ('/injected/file', '0755'),
      ('/injected/file', '4755'),
    ]);
  });
}
