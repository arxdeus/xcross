// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/compose/compose_simulator_signing.dart';
import 'package:xcross/src/shared/runtime/compose_simulator_capability.dart';

@internal
final class MacOSComposeSimulatorCapability<T extends MacOSHostInterface>
    implements ComposeSimulatorCapability<T> {
  const MacOSComposeSimulatorCapability(this.signing);
  final ComposeSimulatorSigning<T> signing;
  @override
  T get host => signing.host;
  @override
  ComposeSimulatorSigning<T> requireSigning() => signing;
}
