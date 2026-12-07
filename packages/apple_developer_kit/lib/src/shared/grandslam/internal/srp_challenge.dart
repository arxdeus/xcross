// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';

/// What `o=init` hands back: everything needed to answer the challenge.
@internal
@immutable
final class SrpChallenge {
  const SrpChallenge({
    required this.protocol,
    required this.cookie,
    required this.salt,
    required this.iterations,
    required this.serverPublicKey,
  });

  final String protocol;
  final String cookie;
  final Uint8List salt;
  final int iterations;
  final Uint8List serverPublicKey;
}
