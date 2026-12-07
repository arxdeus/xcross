// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/setup/setup_script_host.dart';

@internal
final class PosixSetupScript implements SetupScriptHost {
  PosixSetupScript(this.host);

  final PlatformHostInterface host;

  String get _directory =>
      host.paths.context.join(host.paths.cacheRoot, 'setup-scripts');

  @override
  File cachedFile(String digest, {String? extension}) => host.fileSystem.file(
    host.paths.context.join(
      _directory,
      extension == null ? digest : '$digest.$extension',
    ),
  );

  @override
  File cachePointer(String digest) => host.fileSystem.file(
    host.paths.context.join(_directory, '$digest.current'),
  );

  @override
  Future<String> locate(String command) async => command;

  @override
  void replace(File temporary, File destination) =>
      temporary.renameSync(destination.path);
}
