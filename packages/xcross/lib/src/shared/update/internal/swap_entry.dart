// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// One file replaced during a swap, and where its predecessor was parked so
/// the whole set can be rolled back as a unit.
@internal
@immutable
final class SwapEntry {
  const SwapEntry({
    required this.target,
    required this.backup,
    this.tree = false,
  });

  /// The installed path that now holds the new file.
  final String target;

  /// The renamed-aside previous file, or null when [target] is new.
  final String? backup;

  // studio: 050 — a whole folder (the simulator payload), moved as one.
  final bool tree;
}
