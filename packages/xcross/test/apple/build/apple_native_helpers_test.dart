// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/build/apple_native_helpers.dart';

void main() {
  test(
    'normalizeSwiftVersion maps SWIFT_VERSION to a swiftc language mode',
    () {
      final cases = <String?, String?>{
        null: null,
        '': null,
        for (final mode in AppleNativeHelpers.swiftLanguageModes) mode: mode,
        ' 5 ': '5',
        '5.0': '5',
        '5.5': '5',
        '5.9.2': '5',
        '4.0': '4',
        '4.20': '4',
        '6.0': '6',
        '7.0': '7',
        r'$(SWIFT_VERSION)': r'$(SWIFT_VERSION)',
      };
      for (final MapEntry(:key, :value) in cases.entries) {
        expect(
          AppleNativeHelpers.normalizeSwiftVersion(key),
          value,
          reason: 'SWIFT_VERSION = $key',
        );
      }
    },
  );
}
