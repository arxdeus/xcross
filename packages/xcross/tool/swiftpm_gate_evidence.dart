// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:xcross/src/composition/native_runtime.dart';

Future<void> main(List<String> arguments) async {
  final context = createNativeXcrossContext();
  await context.swiftPmGate.run(arguments);
}
