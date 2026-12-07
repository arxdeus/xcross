// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:apple_developer_kit/src/shared/signing/internal/loose_binary.dart';
import 'package:apple_developer_kit/src/shared/signing/internal/resolved_bundle.dart';
import 'package:meta/meta.dart';

/// The whole resolved bundle tree a [BundleSigner] is about to sign.
@internal
@immutable
final class BundlePlan {
  const BundlePlan(this.bundles, this.looseBinaries);

  final List<ResolvedBundle> bundles;
  final List<LooseBinary> looseBinaries;

  ResolvedBundle get root => bundles.singleWhere((bundle) => bundle.isRoot);
}
