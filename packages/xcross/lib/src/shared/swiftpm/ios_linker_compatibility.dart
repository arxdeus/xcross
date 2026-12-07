// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

/// Swift driver arguments needed when linking Objective-C plugin packages.
///
/// `-ObjC` loads archive members that define Objective-C categories. The lld
/// compatibility flags retain those category and stub symbols when linking on
/// cross hosts. `-headerpad_max_install_names` leaves room to rename each
/// product dylib to the framework install name the app embeds it under
/// (see `SwiftPmDynamicProduct`), as Xcode links its products.
@internal
const List<String> objectiveCLinkerSwiftDriverArguments = [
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
];

@internal
const List<String> objectiveCSmallStubSwiftDriverArguments = [
  '-Xswiftc',
  '-Xlinker',
  '-Xswiftc',
  '-objc_stubs_small',
];
