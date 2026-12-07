// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';

@internal
abstract interface class SwiftPmCheckoutGitPolicy {
  String linkText(String text);
  List<String> get checkoutArguments;
}

@internal
abstract interface class SwiftPmCheckoutFallback {
  Future<bool> materialize(
    String root,
    Map<String, String> links,
    Map<String, String> targets,
    Map<String, String> resolved,
    List<Map<String, Object?>> records,
  );
}
