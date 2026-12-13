// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';

/// Drops storyboard keys whose compiled `.storyboardc` is not in the bundle,
/// on a plist dict.
///
/// `UIApplicationMain` raises when `UIMainStoryboardFile` names a missing
/// storyboard, and a scene configuration naming one fails to connect. An
/// uncompiled launch storyboard becomes the system `UILaunchScreen`.
@internal
final class InfoPlistStoryboards {
  InfoPlistStoryboards(this.fileSystem, this.paths);

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  static const _keys = {
    'UIMainStoryboardFile',
    'UILaunchStoryboardName',
    'UISceneStoryboardFile',
  };

  /// Strips, in place, every storyboard key of [plist] (at any depth, and
  /// their `~device` variants) naming a storyboard missing from [bundleDir].
  void stripUnsatisfiable(
    InfoPlistDict plist,
    String bundleDir, {
    void Function(String key, String name)? onRemoved,
  }) {
    final cache = <String, bool>{};
    bool compiled(String name) => cache[name] ??= _hasCompiled(name, bundleDir);
    var droppedLaunch = false;
    void strip(Map<String, Object?> dict, {required bool top}) {
      for (final key in dict.keys.toList()) {
        final value = dict[key];
        if (_isStoryboardKey(key) && value is String) {
          if (compiled(value)) continue;
          dict.remove(key);
          onRemoved?.call(key, value);
          if (top && _base(key) == 'UILaunchStoryboardName') {
            droppedLaunch = true;
          }
        } else if (value is Map<String, Object?>) {
          strip(value, top: false);
        } else if (value is List<Object?>) {
          for (final item in value) {
            if (item is Map<String, Object?>) strip(item, top: false);
          }
        }
      }
    }

    final hadScreen = plist.keys.any(_isLaunchScreenKey);
    strip(plist, top: true);
    if (droppedLaunch && !hadScreen) {
      plist['UILaunchScreen'] = <String, Object?>{};
    }
  }

  static bool _isLaunchScreenKey(String key) =>
      key == 'UILaunchScreen' || key.startsWith('UILaunchScreen~');

  static String _base(String key) {
    final tilde = key.indexOf('~');
    return tilde < 0 ? key : key.substring(0, tilde);
  }

  static bool _isStoryboardKey(String key) => _keys.contains(_base(key));

  // NSBundle resolves a storyboard from the bundle root or, as Xcode lays it
  // out, from `Base.lproj` (and the other `.lproj` directories).
  bool _hasCompiled(String name, String bundleDir) {
    final compiled = '$name.storyboardc';
    if (fileSystem.directory(paths.join(bundleDir, compiled)).existsSync()) {
      return true;
    }
    final bundle = fileSystem.directory(bundleDir);
    if (!bundle.existsSync()) return false;
    return bundle
        .listSync(followLinks: false)
        .any(
          (entity) =>
              paths.extension(entity.path) == '.lproj' &&
              fileSystem
                  .directory(paths.join(entity.path, compiled))
                  .existsSync(),
        );
  }
}
