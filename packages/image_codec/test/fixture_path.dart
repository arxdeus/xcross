// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:isolate';

import 'package:meta/meta.dart';

/// Absolute path of `test/fixtures/<sub>` in this package.
///
/// Independent of the working directory, whether the runner starts in the
/// package or at the workspace root.
@internal
String fixturePath([String sub = '']) {
  final lib = Isolate.resolvePackageUriSync(Uri.parse('package:image_codec/'));
  if (lib == null) throw StateError('package:image_codec is not resolvable');
  final path = lib.resolve('../test/fixtures/$sub').toFilePath();
  return path.endsWith('/') || path.endsWith(r'\')
      ? path.substring(0, path.length - 1)
      : path;
}
