// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';

abstract interface class MachineIdentityProvider {
  Future<String> read();
}

abstract interface class AppleFilePermissions {
  void harden(String path);
  void preserve(String path, int mode);
}

final class AppleHostServices {
  const AppleHostServices({
    required this.host,
    required this.machineIdentity,
    required this.permissions,
    this.localeName = 'en_US',
  });

  final String localeName;
  final PlatformHostInterface host;
  final MachineIdentityProvider machineIdentity;
  final AppleFilePermissions permissions;

  String get configDirectory =>
      host.paths.context.join(host.paths.configRoot, 'xcross');

  String pathKey(String path) => host.paths.pathKey(path);
}
