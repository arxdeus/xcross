// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:meta/meta.dart';

/// One filesystem entry found while walking a bundle tree.
@internal
@immutable
final class BundleEntry {
  const BundleEntry(this.path, this.relativePath, this.type);

  final String path;
  final String relativePath;
  final FileSystemEntityType type;
}
