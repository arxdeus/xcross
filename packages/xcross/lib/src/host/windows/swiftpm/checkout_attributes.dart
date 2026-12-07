// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/artifact_filesystem.dart';
import 'package:xcross/src/shared/swiftpm/checkout_attributes.dart';

@internal
final class WindowsSwiftPmCheckoutAttributes
    implements SwiftPmCheckoutAttributes {
  WindowsSwiftPmCheckoutAttributes(this.runner, {required this.fileSystem});
  final ProcessRunner runner;
  final SwiftPmArtifactFileSystem fileSystem;
  @override
  Future<void> clear(String path) async {
    if (fileSystem.typeSync(path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return;
    }
    final result = await runner.run(await runner.locateTool('attrib'), [
      '-R',
      path,
    ]);
    if (result.exitCode != 0) {
      throw FileSystemException(
        'Could not clear read-only checkout placeholder: ${result.stderr}',
        path,
      );
    }
  }
}
