// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog_reader.dart';

/// Checks that `UILaunchScreen` names resolve to asset catalog sets.
@internal
final class LaunchScreenAssets {
  const LaunchScreenAssets._();

  /// Lists a warning for every `UILaunchScreen` color or image name (in the
  /// plain key and its `~iphone`/`~ipad` variants) that no catalog in
  /// [catalogs] defines. iOS silently falls back to a blank launch screen when
  /// a named set is missing from `Assets.car`, so the build only warns.
  static List<String> warnings({
    required String infoPlist,
    required List<String> catalogs,
    required AssetCatalogReader reader,
  }) {
    final Object? root;
    try {
      root = PropertyListSerialization.propertyListWithString(infoPlist);
    } on Object {
      return const [];
    }
    if (root is! Map) return const [];
    return warningsForDict(
      infoPlist: root.cast<Object?, Object?>(),
      catalogs: catalogs,
      reader: reader,
    );
  }

  /// [warnings] for a plist already held as a dict.
  static List<String> warningsForDict({
    required Map<Object?, Object?> infoPlist,
    required List<String> catalogs,
    required AssetCatalogReader reader,
  }) {
    final root = infoPlist;
    final screens = [
      for (final MapEntry(:key, :value) in root.entries)
        if (key is String &&
            (key == 'UILaunchScreen' || key.startsWith('UILaunchScreen~')) &&
            value is Map)
          value.cast<Object?, Object?>(),
    ];
    final wanted = [
      for (final screen in screens)
        for (final key in const ['UIColorName', 'UIImageName'])
          if (screen[key] case final String name when name.isNotEmpty)
            (key, name),
    ];
    if (wanted.isEmpty) return const [];
    final merged = AssetCatalog.merge('', [
      for (final catalog in catalogs) reader.read(catalog).catalog,
    ]);
    final where = catalogs.isEmpty
        ? 'the app has no asset catalog'
        : 'no ${catalogs.map(p.basename).join(', ')} defines it';
    final warnings = <String>{};
    for (final (key, name) in wanted) {
      final isColor = key == 'UIColorName';
      final found = isColor
          ? merged.colorSet(name) != null
          : merged.imageSet(name) != null;
      if (found) continue;
      warnings.add(
        'UILaunchScreen $key $name has no ${isColor ? 'color' : 'image'} '
        'set ($where). The launch screen '
        '${isColor ? 'uses the default background' : 'shows no image'}.',
      );
    }
    return warnings.toList();
  }
}
