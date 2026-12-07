// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// A plist key/value pair Xcode would inject at build time.
@internal
@immutable
final class RequiredPlistKey {
  const RequiredPlistKey({required this.key, required this.value});

  final String key;
  final String value;
}
