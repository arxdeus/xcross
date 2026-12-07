// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';

@internal
abstract interface class AppleToolShimRenderer<
  T extends PlatformHostInterface
> {
  T get host;
  Future<void> install(
    String directory,
    AppleToolShimConfig config, {
    String? toolForwarderExecutable,
  });
}
