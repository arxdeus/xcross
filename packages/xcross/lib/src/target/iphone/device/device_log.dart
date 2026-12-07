// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';

@internal
final class DeviceLog {
  /// A log with no attached process, for exercising the crash-reason buffer.
  @visibleForTesting
  DeviceLog.forTesting({required this.logger})
    : _process = null,
      _pid = 0,
      _cleanup = null;
  DeviceLog._(this._process, this._pid, this.logger, this._cleanup);
  final Future<void> Function(Process)? _cleanup;
  Future<void>? _closing;
  final Log logger;

  static const _cleanupTimeout = Duration(seconds: 2);

  /// How many of the app's own log lines to retain for crash diagnosis.
  ///
  /// Generous on purpose: an iOS app emits a torrent of framework chatter
  /// (networking, reachability, agent bookkeeping) between the abort reason
  /// and the fault itself, and a short buffer loses the one line that
  /// matters.
  @visibleForTesting
  static const recentLineLimit = 400;

  /// How many of those lines to actually print when no reason line was found.
  /// Bounded separately so a crash never dumps hundreds of lines.
  @visibleForTesting
  static const printedLineLimit = 20;

  /// The newest [printedLineLimit] lines, oldest first.
  List<String> get tailLines {
    final all = _recent.toList();
    final from = all.length <= printedLineLimit
        ? 0
        : all.length - printedLineLimit;
    return List.unmodifiable(all.sublist(from));
  }

  final Process? _process;
  final int _pid;

  bool _echoDartOutput = false;
  void Function(String)? _output;

  /// Start echoing the app's Dart output mid-session, for when hot reload
  /// (and with it the VM Service stdout stream) failed to start.
  ///
  /// [replay] first prints the Dart output already received, for a session
  /// whose VM Service never connected: those lines went nowhere, and setup
  /// can poll for a minute before giving up.
  void echoDartOutputFromNowOn({required bool replay}) {
    if (_echoDartOutput) return;
    _echoDartOutput = true;
    final output = _output;
    if (!replay || output == null) return;
    for (final message in _recent) {
      final echoed = echoLine(message, verbose: false, dartOutput: true);
      if (echoed != null) output(echoed);
    }
  }

  StreamSubscription<String>? _stdout;
  StreamSubscription<String>? _stderr;

  /// Ring buffer of the app's most recent log lines, kept even when the
  /// session is not verbose: it is the only place a native crash reason
  /// (`NSException`, `FIRApp` misconfiguration, …) ever shows up.
  final Queue<String> _recent = Queue<String>();

  /// The app's last log lines, oldest first.
  List<String> get recentLines => List.unmodifiable(_recent);

  /// The line that explains a native abort, if the app printed one.
  String? get crashReason {
    for (final line in _recent.toList().reversed) {
      if (_crashReasonPattern.hasMatch(line)) return line.trim();
    }
    return null;
  }

  static final _crashReasonPattern = RegExp(
    'Terminating app due to uncaught exception|'
    'Fatal error|'
    r'\bassertion failed\b|'
    'FATAL EXCEPTION',
    caseSensitive: false,
  );

  @visibleForTesting
  static Map<String, String> processEnvironment(Map<String, String> base) => {
    ...base,
    'PYTHONUNBUFFERED': '1',
    'PYTHONIOENCODING': 'utf-8',
  };

  /// Device-selection arguments for the log stream.
  ///
  /// Deliberately NOT the session transport's args: `--userspace --udid …`
  /// opens a *second* in-process tunnel to a device that already has one,
  /// which stalls for minutes and silently yields no log lines at all — the
  /// app then crashes with no explanation on screen. `syslog` rides plain
  /// usbmux (lockdown), needs neither a tunnel nor a mounted DDI, and streams
  /// immediately.
  @visibleForTesting
  static List<String> deviceSelectionArgs(String? udid) => [
    if (udid != null) ...['--udid', udid],
  ];

  /// Extract the app's own message from one `syslog live --format json`
  /// (or legacy `dvt oslog --format json`) line, dropping other processes.
  @visibleForTesting
  static String? appLogMessage(String line, int pid) {
    try {
      final entry = jsonDecode(line);
      if (entry is! Map<String, dynamic> || entry['pid'] != pid) return null;
      return entry['message'] as String?;
    } on FormatException {
      return null;
    }
  }

  /// The Flutter engine logs the app's Dart output (`print`, `debugPrint`)
  /// under this tag.
  static const _dartOutputPrefix = 'flutter: ';

  /// The line to show live for [message], or null to keep it quiet.
  ///
  /// [verbose] shows everything the app logs. [dartOutput] shows only the
  /// app's Dart output, without the engine's tag, for sessions where the
  /// device log is the only place it arrives.
  @visibleForTesting
  static String? echoLine(
    String message, {
    required bool verbose,
    required bool dartOutput,
  }) {
    if (verbose) return '[device] $message';
    if (dartOutput && message.startsWith(_dartOutputPrefix)) {
      return message.substring(_dartOutputPrefix.length);
    }
    return null;
  }

  /// Start streaming the launched app's logs.
  ///
  /// [verbose] and [echoDartOutput] only decide which lines are echoed live
  /// (see [echoLine]); the stream itself always runs so [crashReason] can
  /// explain a fatal stop.
  static Future<DeviceLog?> start({
    required Pymd pymd,
    required int pid,
    String? udid,
    bool verbose = false,
    bool echoDartOutput = false,
  }) async {
    try {
      final invocation = await pymd.resolve();
      final process = await pymd.runner.start(invocation.executable, [
        ...invocation.prefixArgs,
        'syslog',
        'live',
        ...deviceSelectionArgs(udid),
        '--pid',
        '$pid',
        '--format',
        'json',
      ], environment: processEnvironment(pymd.usbmuxEnvironment()));
      final log =
          DeviceLog._(process, pid, pymd.runner.log, pymd.runner.killTree)
            .._echoDartOutput = echoDartOutput
            .._listen(verbose: verbose, output: pymd.console.writeln);
      unawaited(
        process.exitCode.then((code) {
          if (code != 0) {
            pymd.runner.log.logTrace(
              'device log stream exited with code $code',
            );
          }
        }),
      );
      pymd.runner.log.logTrace('device logs streaming for pid $pid');
      return log;
    } on Object catch (e) {
      pymd.runner.log.logWarn('could not stream device logs: $e');
      return null;
    }
  }

  void _listen({
    required bool verbose,
    required void Function(String) output,
  }) {
    final process = _process!;
    // Verbose already prints every line, Dart output included.
    if (!verbose) _output = output;
    _stdout = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
          final message = appLogMessage(line, _pid);
          if (message == null) return;
          _remember(message);
          final echoed = echoLine(
            message,
            verbose: verbose,
            dartOutput: _echoDartOutput,
          );
          if (echoed != null) output(echoed);
        });
    _stderr = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) => logger.logTrace('device log: $line'));
  }

  @visibleForTesting
  void rememberForTesting(String message) => _remember(message);

  /// Route echoed lines to [output] without a process behind the log.
  @visibleForTesting
  void setOutputForTesting(void Function(String) output) => _output = output;

  void _remember(String message) {
    _recent.addLast(message);
    while (_recent.length > recentLineLimit) {
      _recent.removeFirst();
    }
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    final process = _process;
    if (process == null) return;
    await _cleanup!(process);
    await _stdout?.cancel();
    await _stderr?.cancel();
    try {
      await process.exitCode.timeout(_cleanupTimeout);
    } on TimeoutException {
      logger.logTrace('cleanup device-log timed out');
    }
  }
}
