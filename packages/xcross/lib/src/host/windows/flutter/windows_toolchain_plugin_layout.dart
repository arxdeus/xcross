// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/swiftpm/open_apple_macros.dart';

/// Windows toolchains ship host macro plugins as DLLs beside the compiler,
/// in `<toolchain>\usr\bin`.
@internal
final class WindowsToolchainPluginLayout
    implements ToolchainPluginLayoutInterface {
  const WindowsToolchainPluginLayout();

  @override
  String pluginDirectory(p.Context paths, String runtimeResourcePath) =>
      paths.join(paths.dirname(paths.dirname(runtimeResourcePath)), 'bin');

  @override
  String pluginServer(p.Context paths, String runtimeResourcePath) =>
      paths.join(
        pluginDirectory(paths, runtimeResourcePath),
        'swift-plugin-server.exe',
      );

  @override
  String get pluginLibraryExtension => '.dll';
}
