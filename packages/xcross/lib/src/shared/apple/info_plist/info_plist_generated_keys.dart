// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:meta/meta.dart';

/// Synthesizes Xcode `INFOPLIST_KEY_*` entries from an evaluated build-setting
/// map (supporting `.pbxproj`, `.xcconfig`, and synthetic project settings).
@internal
Map<String, Object?> synthesizeInfoPlistGeneratedKeys(
  Map<String, String> settings,
) {
  final result = <String, Object?>{};
  for (final entry in settings.entries) {
    const prefix = 'INFOPLIST_KEY_';
    if (!entry.key.startsWith(prefix)) continue;
    final key = entry.key.substring(prefix.length);
    if (key.isEmpty) continue;
    final value = entry.value.trim();
    switch (key) {
      case 'UISupportedInterfaceOrientations_iPhone' ||
          'UISupportedInterfaceOrientations':
        result['UISupportedInterfaceOrientations'] = value
            .split(RegExp(r'\s+'))
            .where((s) => s.isNotEmpty)
            .toList();
      case 'UISupportedInterfaceOrientations_iPad':
        result['UISupportedInterfaceOrientations~ipad'] = value
            .split(RegExp(r'\s+'))
            .where((s) => s.isNotEmpty)
            .toList();
      case 'UILaunchScreen_Generation':
        if (_isTruthyPlistFlag(value)) {
          result.putIfAbsent('UILaunchScreen', () => <String, Object?>{});
        }
      case 'UIApplicationSceneManifest_Generation':
        if (_isTruthyPlistFlag(value)) {
          result.putIfAbsent(
            'UIApplicationSceneManifest',
            () => <String, Object?>{
              'UIApplicationSupportsMultipleScenes': false,
            },
          );
        }
      default:
        result[key] = _parsePlistScalar(value);
    }
  }
  return result;
}

bool _isTruthyPlistFlag(String raw) {
  final normalized = raw.trim().toLowerCase();
  return normalized == 'yes' || normalized == 'true' || normalized == '1';
}

Object _parsePlistScalar(String raw) {
  final lower = raw.toLowerCase();
  if (lower == 'yes' || lower == 'true') return true;
  if (lower == 'no' || lower == 'false') return false;
  return raw;
}
