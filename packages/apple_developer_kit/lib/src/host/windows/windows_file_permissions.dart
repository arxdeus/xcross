// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:apple_developer_kit/host/shared/apple_host_services.dart';
import 'package:meta/meta.dart';

@internal
final class WindowsAppleFilePermissions implements AppleFilePermissions {
  const WindowsAppleFilePermissions();

  @override
  void harden(String path) {}

  @override
  void preserve(String path, int mode) {}
}
