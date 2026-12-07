// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// A standalone Mach-O (e.g. a `Frameworks/` dylib) not owned by any bundle.
@internal
@immutable
final class LooseBinary {
  const LooseBinary(this.path, this.relativePath, this.identifier);

  final String path;
  final String relativePath;
  final String identifier;
}
