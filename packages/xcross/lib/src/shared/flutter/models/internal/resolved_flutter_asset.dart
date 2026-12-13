// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/flutter/models/internal/pubspec_asset_transformer.dart';
import 'package:xcross/src/shared/flutter/models/pubspec_info.dart';

/// A bundle entry and the source it reads before any transformations.
@internal
final class ResolvedFlutterAsset {
  const ResolvedFlutterAsset({
    required this.key,
    required this.source,
    this.transformers = const [],
  });

  final String key;
  final String source;
  final List<PubspecAssetTransformer> transformers;
}

/// A package contributing assets, fonts or shaders to the app.
@internal
final class FlutterAssetPackage {
  const FlutterAssetPackage({
    required this.name,
    required this.root,
    required this.info,
  });

  final String name;
  final String root;
  final PubspecInfo info;
}
