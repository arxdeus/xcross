// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:test/test.dart';
import 'package:xcross/src/shared/runtime/version.dart';

void main() {
  test('the committed build identity is unreleased', () {
    expect(XcrossVersion.current, 'unreleased');
    expect(XcrossVersion.isReleased, isFalse);
    expect(XcrossVersion.isDev, isTrue);
    expect(XcrossVersion.describe(), 'xcross unreleased (unreleased build)');
  });
}
