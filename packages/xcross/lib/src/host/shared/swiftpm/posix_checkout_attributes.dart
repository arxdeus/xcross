// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/checkout_attributes.dart';

@internal
final class PosixSwiftPmCheckoutAttributes
    implements SwiftPmCheckoutAttributes {
  const PosixSwiftPmCheckoutAttributes();
  @override
  Future<void> clear(String path) async {}
}
