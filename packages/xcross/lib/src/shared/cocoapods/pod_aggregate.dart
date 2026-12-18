// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';

/// Keep compilation and resource selection on the same host aggregate, even
/// when the application product and its Xcode target have different names.
@internal
PbxObject? podAggregate(
  PbxProject project,
  String appTarget, {
  bool allowSingleFallback = true,
}) {
  final aggregates = [
    ...project.nativeTargets,
    ...project.byIsa('PBXAggregateTarget'),
  ].where((t) => t.string('name')?.startsWith('Pods-') ?? false);
  return aggregates
          .where((t) => t.string('name') == 'Pods-$appTarget')
          .firstOrNull ??
      (allowSingleFallback ? aggregates.singleOrNull : null);
}
