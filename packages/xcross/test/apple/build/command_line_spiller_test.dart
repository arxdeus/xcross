// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';

void main() {
  test('PassthroughCommandLineSpiller returns arguments unchanged', () async {
    const CommandLineSpiller spiller = PassthroughCommandLineSpiller();
    const args = ['swiftc', '-O', '-module-name', 'App', 'main.swift'];

    final result = await spiller.spillIfNeeded(
      args,
      scratchDirectory: '/tmp/scratch',
      toolName: 'swiftc',
    );

    expect(result, args);
  });
}
