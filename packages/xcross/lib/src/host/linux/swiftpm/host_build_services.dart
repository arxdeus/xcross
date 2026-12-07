// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_host_build_services.dart';

@internal
final class LinuxSwiftPmHostBuildServices<T extends PlatformHostInterface>
    extends PosixSwiftPmHostBuildServices<T> {
  LinuxSwiftPmHostBuildServices({
    required super.target,
    required super.filesystem,
    required super.sdkIdentity,
  });
  @override
  Future<void> rewriteDylib(String path, Set<String> names) => Future.value();
}
