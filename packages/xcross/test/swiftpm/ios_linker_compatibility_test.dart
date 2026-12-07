// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:test/test.dart';
import 'package:xcross/src/shared/swiftpm/ios_linker_compatibility.dart';

void main() {
  test('provides Objective-C linker flags as Swift driver arguments', () {
    expect(objectiveCLinkerSwiftDriverArguments, [
      '-Xswiftc',
      '-Xlinker',
      '-Xswiftc',
      '-ObjC',
      '-Xswiftc',
      '-Xlinker',
      '-Xswiftc',
      '-no_objc_category_merging',
      '-Xswiftc',
      '-Xlinker',
      '-Xswiftc',
      '-headerpad_max_install_names',
    ]);
    expect(objectiveCSmallStubSwiftDriverArguments, [
      '-Xswiftc',
      '-Xlinker',
      '-Xswiftc',
      '-objc_stubs_small',
    ]);
  });
}
