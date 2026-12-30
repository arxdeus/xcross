// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:test/test.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';

void main() {
  test('libraries keep their place after a force-loaded archive', () {
    expect(
      swiftPmOrderedLinkFlags([
        '-L/products',
        '-lVendored',
        ...['-l', 'z'],
        ...['-Xlinker', '-lc++'],
        ...['-framework', 'UIKit'],
        '/products/libOther.a',
      ]),
      [
        '-L/products',
        ...['-Xlinker', '-lVendored'],
        ...['-Xlinker', '-lz'],
        ...['-Xlinker', '-lc++'],
        ...['-framework', 'UIKit'],
        ...['-Xlinker', '/products/libOther.a'],
      ],
    );
  });
}
