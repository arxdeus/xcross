// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// The folders of an `.app` that hold `.appex` bundles, as Xcode lays them
/// out: `PlugIns` for app extensions (`NSExtension`), `Extensions` for
/// ExtensionKit extensions (`EXAppExtensionAttributes`, product type
/// `com.apple.product-type.extensionkit-extension`). installd refuses an
/// ExtensionKit extension anywhere but `Extensions` (IXErrorDomain 17).
@internal
abstract final class AppleExtensionFolders {
  static const plugIns = 'PlugIns';
  static const extensionKit = 'Extensions';
  static const all = [plugIns, extensionKit];

  /// The folder Xcode embeds a target of [productType] in.
  static String forProductType(String? productType) =>
      productType == 'com.apple.product-type.extensionkit-extension'
      ? extensionKit
      : plugIns;

  /// Every `.appex` directly inside [bundlePath]'s extension folders:
  /// `PlugIns` first, each folder sorted by name. Links are not followed.
  static List<String> appexPaths(
    HostFileSystemInterface fileSystem,
    p.Context paths,
    String bundlePath,
  ) => [
    for (final folder in all)
      ..._appexIn(fileSystem, paths, bundlePath, folder),
  ];

  static List<String> _appexIn(
    HostFileSystemInterface fileSystem,
    p.Context paths,
    String bundlePath,
    String folder,
  ) {
    final dir = fileSystem.directory(paths.join(bundlePath, folder));
    if (!dir.existsSync()) return const [];
    return [
      for (final entry in dir.listSync(followLinks: false))
        if (entry is Directory && paths.extension(entry.path) == '.appex')
          paths.join(bundlePath, folder, paths.basename(entry.path)),
    ]..sort();
  }
}
