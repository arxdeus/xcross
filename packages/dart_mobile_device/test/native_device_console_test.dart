// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:dart_mobile_device/host/shared/console/native_device_console.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';

void main() {
  test('rejects character devices like /dev/null without terminal modes', () {
    final input = ConsoleTestStdin(hasTerminal: true, echo: null);
    final console = NativeDeviceConsole(input: input, output: stdout);
    expect(console.inputHasTerminal, isFalse);
  });

  test('recognizes a terminal even when echo is disabled', () {
    final input = ConsoleTestStdin(hasTerminal: true, echo: false);
    final console = NativeDeviceConsole(input: input, output: stdout);
    expect(console.inputHasTerminal, isTrue);
  });

  test('does not probe terminal modes on a pipe', () {
    final input = ConsoleTestStdin(hasTerminal: false, echo: null);
    final console = NativeDeviceConsole(input: input, output: stdout);
    expect(console.inputHasTerminal, isFalse);
  });
}

@internal
final class ConsoleTestStdin implements Stdin {
  ConsoleTestStdin({required this.hasTerminal, required this.echo});

  @override
  final bool hasTerminal;
  final bool? echo;

  @override
  bool get echoMode {
    if (!hasTerminal) fail('unexpected terminal probe on a pipe');
    return echo ?? (throw const StdinException('Not a terminal'));
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
