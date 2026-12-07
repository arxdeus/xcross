// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/config/project_settings.dart';

/// Flutter SDK pinned by the project settings at `roots.flutterSdk`.
///
/// Relative paths resolve against the project root and symlinks are followed,
/// so any version manager that keeps a per-project SDK link can be used.
@internal
String? projectFlutterSdk(
  HostFileSystemInterface fileSystem,
  String projectRoot,
) {
  final pinned = ProjectSettings(
    fileSystem: fileSystem,
    projectRoot: projectRoot,
  ).readPath(const ['roots', 'flutterSdk']);
  if (pinned == null || pinned.isEmpty) return null;
  final path = p.normalize(p.join(projectRoot, pinned));
  if (fileSystem.directory(path).existsSync() ||
      fileSystem.link(path).existsSync()) {
    return fileSystem.directory(path).resolveSymbolicLinksSync();
  }
  return path;
}
