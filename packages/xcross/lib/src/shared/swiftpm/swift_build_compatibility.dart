// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// SwiftPM 6.3 changed both SwiftBuildSystem's arena and its OTHER_LDFLAGS.
@internal
enum SwiftBuildCompatibility {
  swift62,
  current;

  static SwiftBuildCompatibility fromVersion(String output) =>
      RegExp(r'\bSwift 6\.2\b').hasMatch(output) ? swift62 : current;

  /// 6.2 copies linker values directly into OTHER_LDFLAGS. Pass a literal
  /// -Xlinker before each value, as 6.3's asSwiftcLinkerFlags does for us.
  List<String> linkerArgument(String value) => [
    if (this == swift62) ...['-Xlinker', '-Xlinker'],
    '-Xlinker',
    value,
  ];
}
