// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:meta/meta.dart';

/// Swift Build's ld64-style dependency file: NUL-terminated version, input
/// and output records. Use build paths, not host-specific I/O prefixes.
@internal
List<int> swiftBuildDependencyInfo({
  required Iterable<String> inputs,
  required String output,
}) => [
  0,
  ...utf8.encode('xcross'),
  0,
  for (final input in inputs) ...[0x10, ...utf8.encode(input), 0],
  0x40,
  ...utf8.encode(output),
  0,
];
