// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:io';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:meta/meta.dart';

@internal
final class TestLogOutput implements LogOutput {
  TestLogOutput({this.supportsAnsi = false, this.terminalColumns = 80});

  final messages = <String>[];
  @override
  final bool supportsAnsi;
  @override
  final int terminalColumns;
  @override
  void stdout(String message) => messages.add(message);
  @override
  void stderr(String message) => messages.add(message);
  @override
  void write(String message) => messages.add(message);
}

@internal
Log testLog() => Log(output: TestLogOutput());

@internal
final class TestByteConsumer implements StreamConsumer<List<int>> {
  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.forEach((_) {});
  @override
  Future<void> close() async {}
}

@internal
IOSink testByteSink() => IOSink(TestByteConsumer());
