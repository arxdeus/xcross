// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// One step in an asset or shader's ordered transformer list.
@internal
final class PubspecAssetTransformer {
  const PubspecAssetTransformer({required this.package, this.args = const []});

  final String package;
  final List<String> args;
}
