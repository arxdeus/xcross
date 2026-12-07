// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

abstract interface class DeviceConsole {
  Stream<void> get interrupts;
  bool get inputHasTerminal;
  bool get outputHasTerminal;
  bool get echoMode;
  set echoMode(bool value);
  bool get lineMode;
  set lineMode(bool value);
  String? readLine();
  void write(String value);
  void writeln(String value);
  void add(List<int> value);
}
