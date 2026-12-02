// studio: 050 — the CLI between Studio and the simulator window (C-59,
// T-M2-157).
//
// Window -> CLI: every SimControl event becomes an xcross NDJSON event of the
// same `sim_*` type; the window's `ack` of a Studio command becomes `sim_ack`
// with Studio's own id, and only then (a command is acknowledged after the
// window, and through it the app, applied it).
// Studio -> CLI: one SimControl command per line on the CLI's standard input.
// Each line is checked like user input (size, JSON, version, id, command,
// arguments); a bad line gets one `sim_error` and never ends the run.
@internal
library;

import 'dart:async';
import 'dart:convert';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/sim/sim_window.dart';

/// Writes one NDJSON event (`type` plus fields; the writer adds `v`).
@internal
typedef SimEmit = void Function(String type, Map<String, Object?> fields);

/// Faults that only tests switch on, to prove that the tests catch them.
@internal
enum SimPlant {
  none,

  /// Studio's command is acknowledged as soon as it is forwarded, before the
  /// window applied it.
  ackEarly,
}

/// The answer of the window to a command the CLI itself sent.
@internal
@immutable
final class SimAnswer {
  const SimAnswer.ok(this.result) : code = null, message = null, action = null;

  const SimAnswer.error(this.code, this.message, this.action) : result = null;

  final Map<String, Object?>? result;
  final String? code;
  final String? message;
  final String? action;

  bool get ok => code == null;
}

/// One SimControl session with the window.
@internal
final class SimBridge {
  SimBridge({
    required this.window,
    required this.event,
    this.plant = SimPlant.none,
  });

  /// The longest command line accepted from Studio (the window's own limit).
  static const maxLine = 64 * 1024;

  /// Commands Studio may send during a run. `run` and `erase` belong to the
  /// CLI and the window's own box; the other C-59 names are not built yet.
  static const studioCommands = {
    'state',
    'devices',
    'stop',
    'force_quit',
    'rotate',
    'appearance',
    'text_size',
    'screenshot',
    'memory_warning',
    'home',
    'lock',
    'app_switcher',
    'open_app',
    'keyboard',
    'volume',
  };

  /// One-letter keys for a person at a terminal (Studio sends JSON).
  static const keys = {
    'q': 'stop',
    'o': 'rotate',
    'a': 'appearance',
    's': 'screenshot',
    'h': 'home',
    'l': 'lock',
    'm': 'memory_warning',
  };

  final SimWindowProcess window;
  final SimPlant plant;

  /// Writes the CLI's NDJSON events.
  final SimEmit event;

  final _ready = Completer<Map<String, Object?>>();
  final _exited = Completer<Map<String, Object?>>();
  final _gone = Completer<int>();
  final _linesDone = Completer<void>();
  final _pending = <int, SimPendingCommand>{};
  var _nextId = 0;
  StreamSubscription<String>? _lines;

  /// The last `sim_state` the window sent (for the terminal keys).
  Map<String, Object?> state = const {};

  /// The window's `sim_ready`.
  Future<Map<String, Object?>> get ready => _ready.future;

  /// The window's `sim_exited` (the app's run ended).
  Future<Map<String, Object?>> get exited => _exited.future;

  /// The window process ended, with its exit code.
  Future<int> get gone => _gone.future;

  bool get windowGone => _gone.isCompleted;

  /// Starts reading the window.
  void attach() {
    _lines = window.lines.listen(
      onWindowLine,
      onError: (Object _) {},
      onDone: () => _linesDone.isCompleted ? null : _linesDone.complete(),
    );
    unawaited(
      window.exitCode.then(
        _windowEnded,
        onError: (Object _) => _windowEnded(-1),
      ),
    );
  }

  /// Sends [cmd] for the CLI itself; completes with the window's answer.
  Future<SimAnswer> request(
    String cmd, {
    Map<String, Object?>? args,
    Duration timeout = const Duration(seconds: 30),
  }) {
    if (windowGone) {
      return Future.value(
        const SimAnswer.error(
          'sim.not_running',
          'The simulator window has ended.',
          'Run the app again.',
        ),
      );
    }
    final id = ++_nextId;
    final pending = SimPendingCommand.cli(cmd);
    _pending[id] = pending;
    window.writeLine(_command(id, cmd, args));
    return pending.answer!.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(id);
        return SimAnswer.error(
          'sim.timeout',
          'The simulator did not answer $cmd in ${timeout.inSeconds} s.',
          'Stop the run and start it again.',
        );
      },
    );
  }

  /// One line from Studio (or a person at a terminal).
  void onStudioLine(String raw) {
    final line = raw.trim();
    if (line.isEmpty) return;
    if (utf8.encode(line).length > maxLine) {
      _studioError(null, 'sim.too_large', 'The command is longer than 64 KiB.');
      return;
    }
    if (!line.startsWith('{')) {
      final cmd = keys[line];
      if (cmd == null) {
        _studioError(
          null,
          'sim.bad_request',
          'Not a simulator command. Keys: q stop, o rotate, a light/dark, '
              's screenshot, h home, l lock, m memory warning.',
        );
        return;
      }
      _forward(null, cmd, _keyArgs(cmd));
      return;
    }
    final Object? json;
    try {
      json = jsonDecode(line);
    } on FormatException {
      _studioError(null, 'sim.bad_json', 'The command is not valid JSON.');
      return;
    }
    if (json is! Map<String, Object?>) {
      _studioError(null, 'sim.bad_request', 'A command is one JSON object.');
      return;
    }
    final id = json['id'];
    final validId =
        id is int || id is String && id.isNotEmpty && id.length <= 64;
    if (!validId) {
      _studioError(null, 'sim.bad_request', 'The command has no usable id.');
      return;
    }
    if (json['v'] != 1) {
      _studioError(
        id,
        'sim.bad_version',
        'Only SimControl version 1 is known.',
      );
      return;
    }
    final cmd = json['cmd'];
    if (cmd is! String || !studioCommands.contains(cmd)) {
      _studioError(
        id,
        'sim.unknown_command',
        cmd is String
            ? 'The simulator has no command "${_short(cmd)}" here.'
            : 'The command has no name.',
      );
      return;
    }
    final args = json['args'];
    if (args != null && args is! Map<String, Object?>) {
      _studioError(id, 'sim.bad_request', 'The arguments are not an object.');
      return;
    }
    _forward(id, cmd, args as Map<String, Object?>?);
  }

  /// One line from the window.
  void onWindowLine(String line) {
    final Map<String, Object?> message;
    try {
      final json = jsonDecode(line);
      if (json is! Map<String, Object?>) return;
      message = json;
    } on FormatException {
      event('log', {'level': 'trace', 'message': 'simulator: $line'});
      return;
    }
    final type = message['type'];
    if (type is! String) return;
    final id = message['id'];
    if ((type == 'ack' || type == 'sim_error') && id is int) {
      final pending = _pending.remove(id);
      if (pending != null) {
        _answer(pending, type, message);
        return;
      }
    }
    final fields = _fields(message);
    // The SimControl events of C-59 that the window sends today, under the
    // same names; others are left out until the protocol schema has them.
    switch (type) {
      case 'sim_ready':
        final ready = {...fields, 'windowPid': window.pid};
        if (!_ready.isCompleted) _ready.complete(ready);
        event('sim_ready', {...ready});
      case 'sim_started':
        event('sim_started', {...fields});
      case 'sim_first_frame':
        event('sim_first_frame', {...fields});
      case 'sim_state':
        state = Map.of(fields);
        event('sim_state', {...fields});
      case 'sim_screenshot':
        event('sim_screenshot', {...fields});
      case 'sim_exited':
        if (!_exited.isCompleted) _exited.complete(fields);
        event('sim_exited', {...fields});
      case 'sim_error':
        event('sim_error', {...fields});
      default:
        // An answer nobody waits for (timed out), or a type not known here.
        return;
    }
  }

  /// Ends the window's input and waits for it to close; kills it after
  /// [grace].
  Future<int> close({Duration grace = const Duration(seconds: 5)}) async {
    await window.closeInput();
    final code = await gone.timeout(
      grace,
      onTimeout: () {
        window.kill();
        return gone.timeout(const Duration(seconds: 5), onTimeout: () => -1);
      },
    );
    // The last lines (the answer to stop) may still be on their way.
    await _linesDone.future.timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );
    await _lines?.cancel();
    return code;
  }

  void _forward(Object? studioId, String cmd, Map<String, Object?>? args) {
    if (windowGone) {
      _studioError(
        studioId,
        'sim.not_running',
        'The simulator has ended; run the app again.',
      );
      return;
    }
    final id = ++_nextId;
    if (plant == SimPlant.ackEarly) {
      // Planted fault (tests only): answered before the window applied it.
      event('sim_ack', {
        'id': studioId,
        'cmd': cmd,
        'ok': true,
        'result': const <String, Object?>{},
      });
    } else {
      _pending[id] = SimPendingCommand.studio(studioId, cmd);
    }
    window.writeLine(_command(id, cmd, args));
  }

  void _answer(
    SimPendingCommand pending,
    String type,
    Map<String, Object?> message,
  ) {
    final result = message['result'];
    if (pending.answer case final completer?) {
      completer.complete(
        type == 'ack'
            ? SimAnswer.ok(result is Map<String, Object?> ? result : const {})
            : SimAnswer.error(
                _text(message['code']) ?? 'sim.error',
                _text(message['message']) ?? 'The simulator refused it.',
                _text(message['action']),
              ),
      );
      return;
    }
    if (type == 'ack') {
      event('sim_ack', {
        'id': pending.studioId,
        'cmd': pending.cmd,
        'ok': true,
        'result': result is Map<String, Object?>
            ? result
            : const <String, Object?>{},
      });
    } else {
      event('sim_error', {
        'id': pending.studioId,
        'cmd': pending.cmd,
        'code': _text(message['code']) ?? 'sim.error',
        'message': _text(message['message']) ?? 'The simulator refused it.',
        'action': ?_text(message['action']),
      });
    }
  }

  void _windowEnded(int code) {
    if (_gone.isCompleted) return;
    _gone.complete(code);
    for (final pending in _pending.values) {
      _answer(pending, 'sim_error', {
        'code': 'sim.not_running',
        'message': 'The simulator window ended before it answered.',
        'action': 'Run the app again.',
      });
    }
    _pending.clear();
  }

  void _studioError(Object? id, String code, String message) =>
      event('sim_error', {'id': id, 'code': code, 'message': message});

  Map<String, Object?>? _keyArgs(String cmd) => switch (cmd) {
    'rotate' =>
      state['orientation'] == 'portrait' || state['orientation'] == null
          ? {'dir': 'left'}
          : {'to': 'portrait'},
    'lock' => {'on': state['view'] != 'lock'},
    _ => null,
  };

  static String _command(int id, String cmd, Map<String, Object?>? args) =>
      jsonEncode({'v': 1, 'id': id, 'cmd': cmd, 'args': ?args});

  static Map<String, Object?> _fields(Map<String, Object?> event) => {
    for (final MapEntry(:key, :value) in event.entries)
      if (key != 'v' && key != 'type') key: value,
  };

  static String? _text(Object? value) => value is String ? value : null;

  static String _short(String text) =>
      text.length <= 40 ? text : '${text.substring(0, 40)}…';
}

/// A command that waits for the window's answer.
@internal
final class SimPendingCommand {
  SimPendingCommand.cli(this.cmd)
    : studioId = null,
      answer = Completer<SimAnswer>();

  SimPendingCommand.studio(this.studioId, this.cmd) : answer = null;

  final Object? studioId;
  final String cmd;
  final Completer<SimAnswer>? answer;
}
