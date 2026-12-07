// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// The identifiers a provisioning profile contributes to a signature.
@internal
@immutable
final class ProfileIdentity {
  const ProfileIdentity({
    required this.teamIdentifier,
    required this.entitlements,
    required this.applicationIdentifier,
    required this.applicationIdentifierPrefix,
  });

  final String teamIdentifier;
  final Map<String, Object?> entitlements;
  final String applicationIdentifier;
  final String applicationIdentifierPrefix;
}
