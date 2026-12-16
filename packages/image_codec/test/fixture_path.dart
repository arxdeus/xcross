// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:isolate';

import 'package:meta/meta.dart';

/// Absolute path of `test/fixtures/<sub>` in this package.
///
/// Independent of the working directory, so the tests pass both from the
/// package (`dart test`) and from the workspace root
/// (`dart test packages/image_codec`, as the integration workflow runs them).
@internal
String fixturePath([String sub = '']) {
  final lib = Isolate.resolvePackageUriSync(Uri.parse('package:image_codec/'));
  if (lib == null) throw StateError('package:image_codec is not resolvable');
  final path = lib.resolve('../test/fixtures/$sub').toFilePath();
  return path.endsWith('/') || path.endsWith(r'\')
      ? path.substring(0, path.length - 1)
      : path;
}
