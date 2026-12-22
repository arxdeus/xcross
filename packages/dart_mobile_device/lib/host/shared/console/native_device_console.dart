// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:dart_mobile_device/shared/console/device_console.dart';

final class NativeDeviceConsole implements DeviceConsole {
  const NativeDeviceConsole({required this.input, required this.output});
  @override
  Stream<void> get interrupts => ProcessSignal.sigint.watch().map((_) {});
  final Stdin input;
  final Stdout output;
  @override
  bool get inputHasTerminal {
    if (!input.hasTerminal) return false;
    // Dart also reports character devices such as /dev/null as terminals.
    // A real terminal allows reading its modes, even when echo is off.
    try {
      input.echoMode;
      return true;
    } on StdinException {
      return false;
    }
  }

  @override
  bool get outputHasTerminal => output.hasTerminal;
  @override
  bool get echoMode => input.echoMode;
  @override
  set echoMode(bool value) => input.echoMode = value;
  @override
  bool get lineMode => input.lineMode;
  @override
  set lineMode(bool value) => input.lineMode = value;
  @override
  String? readLine() => input.readLineSync();
  @override
  void write(String value) => output.write(value);
  @override
  void writeln(String value) => output.writeln(value);
  @override
  void add(List<int> value) => output.add(value);
}
