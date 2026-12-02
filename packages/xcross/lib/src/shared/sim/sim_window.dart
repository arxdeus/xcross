// studio: 050 — the simulator's window program as a child process (C-59).
//
// The window speaks SimControl on its standard input and output
// (`--control stdio`, NDJSON, one object per line). The pipe belongs to the
// CLI and the window only; it ends when either side ends (end of input = the
// app is stopped and the window closes).
@internal
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';

/// The window process as the bridge sees it (a fake in tests).
@internal
abstract interface class SimWindowProcess {
  int get pid;

  /// Lines the window wrote to its standard output, without line ends.
  Stream<String> get lines;

  /// Writes one line to the window's standard input.
  void writeLine(String line);

  /// Ends the window's standard input (the window stops the app and closes).
  Future<void> closeInput();

  Future<int> get exitCode;

  void kill();
}

/// Starts the window program with [arguments].
@internal
typedef SimWindowStarter =
    Future<SimWindowProcess> Function(String window, List<String> arguments);

/// [SimWindowProcess] over a `dart:io` [Process].
@internal
final class IoSimWindowProcess implements SimWindowProcess {
  IoSimWindowProcess(this._process)
    : lines = _process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .asBroadcastStream() {
    // Drained so a chatty standard error can never block the window.
    _process.stderr.listen((_) {}, onError: (Object _) {});
  }

  final Process _process;
  bool _inputClosed = false;

  @override
  int get pid => _process.pid;

  @override
  final Stream<String> lines;

  @override
  void writeLine(String line) {
    if (_inputClosed) return;
    try {
      _process.stdin.add(utf8.encode('$line\n'));
    } on Object {
      _inputClosed = true;
    }
  }

  @override
  Future<void> closeInput() async {
    if (_inputClosed) return;
    _inputClosed = true;
    try {
      await _process.stdin.flush();
      await _process.stdin.close();
    } on Object {
      // The window has gone already.
    }
  }

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  void kill() => _process.kill();
}

/// The window's arguments for one SimControl session.
@internal
List<String> simWindowArguments({
  required String dataFolder,
  String? device,
  bool background = false,
}) => [
  '--control',
  'stdio',
  if (background) '--no-activate',
  '--data-dir',
  dataFolder,
  if (device != null) ...['--device', device],
];
