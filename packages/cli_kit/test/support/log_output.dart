// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:meta/meta.dart';

@internal
class RecordingLogOutput implements LogOutput {
  RecordingLogOutput({this.supportsAnsi = false, this.terminalColumns = 80});
  @override
  final bool supportsAnsi;
  @override
  final int terminalColumns;
  final List<String> lines = [];
  final List<String> errors = [];
  final List<String> writes = [];
  @override
  void stdout(String message) => lines.add(message);
  @override
  void stderr(String message) => errors.add(message);
  @override
  void write(String message) => writes.add(message);
}

@internal
final class ThrowingLogOutput extends RecordingLogOutput {
  ThrowingLogOutput({super.supportsAnsi, this.failWriteAt, this.failStdoutAt});
  final int? failWriteAt;
  final int? failStdoutAt;
  int writeAttempts = 0;
  int stdoutAttempts = 0;
  final error = StateError('output failed');
  @override
  void write(String message) {
    writeAttempts++;
    if (failWriteAt != null && writeAttempts >= failWriteAt!) throw error;
    super.write(message);
  }

  @override
  void stdout(String message) {
    stdoutAttempts++;
    if (failStdoutAt != null && stdoutAttempts >= failStdoutAt!) throw error;
    super.stdout(message);
  }
}
