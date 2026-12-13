// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/flutter/models/internal/pubspec_asset_transformer.dart';

/// One `flutter: assets:` entry: a bare path or `{path, flavors, platforms,
/// transformers}`. A trailing `/` names a directory (non-recursive).
@internal
final class PubspecAsset {
  const PubspecAsset({
    required this.path,
    this.flavors = const {},
    this.platforms = const {},
    this.transformers = const [],
  });

  /// File or directory, relative to `pubspec.yaml`.
  final String path;
  final Set<String> flavors;
  final Set<String> platforms;
  final List<PubspecAssetTransformer> transformers;

  bool get isDirectory => path.endsWith('/');

  /// Same selection rule as flutter_tools' `_Asset.matchesFlavor` and
  /// `matchesPlatform`.
  bool appliesTo({required String? flavor, required String platform}) =>
      (flavors.isEmpty || (flavor != null && flavors.contains(flavor))) &&
      (platforms.isEmpty || platforms.contains(platform));
}
