// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';

import 'package:cli_kit/shared/logging/logging.dart';

enum ProgressUnit { bytes, items }

final class ProgressBar {
  ProgressBar(
    this.label, {
    required this.log,
    this.total = -1,
    this.unit = ProgressUnit.bytes,
    this.showElapsed = false,
    String? glyph,
  }) : _glyph = glyph ?? log.glyph.download,
       _stopwatch = Stopwatch()..start(),
       _isTty = log.ansi.useAnsi && !log.isVerbose && log.events == null {
    if (log.events == null) log.stopStep();
  }

  static const _barWidth = 24;
  static const _renderIntervalMs = 100;

  final Log log;
  final String label;
  final ProgressUnit unit;
  final bool showElapsed;
  final String _glyph;
  final Stopwatch _stopwatch;
  final bool _isTty;

  int total;

  int _current = 0;
  String _note = '';
  int _lastRenderMs = -_renderIntervalMs;
  int _lastLoggedDecile = -1;
  bool _done = false;
  Timer? _timer;

  int get current => _current;

  Duration get elapsed => _stopwatch.elapsed;

  String get note => _note;

  set note(String value) {
    if (value == _note) return;
    _note = value;
    _report();
  }

  void add(int amount) => update(_current + amount);

  void update(int amount) {
    final completed = total > 0 && _current < total && amount >= total;
    _current = amount;
    _report(force: completed);
  }

  void finish([String? detail]) {
    final events = log.events;
    if (!_done && events != null) _emitProgress(events, done: true);
    _close(() {
      if (_isTty &&
          showElapsed &&
          total > 0 &&
          _current == total &&
          detail == null) {
        log.logStatus(_frame(elapsed.inMilliseconds, complete: true));
        return;
      }
      final timing = showElapsed ? ' in ${Step.formatElapsed(elapsed)}' : '';
      log.logDone(label, detail ?? '${_format(_current)}$timing');
    });
  }

  void fail([String? message]) => _close(() {
    final text = message ?? label;
    if (log.events != null) {
      log.logError(text);
    } else {
      log.logStatus('${log.glyph.bad}$text');
    }
  });

  void _close(void Function() line) {
    if (_done) return;
    _done = true;
    _timer?.cancel();
    _stopwatch.stop();
    if (_isTty) log.output.write('\r\x1B[K');
    line();
  }

  void _report({bool force = false}) {
    if (_done) return;
    if (log.events case final sink?) {
      _emitProgress(sink);
      return;
    }
    if (!_isTty) {
      _logNextDecile();
      return;
    }
    final elapsedMs = _stopwatch.elapsedMilliseconds;
    if (!force && elapsedMs - _lastRenderMs < _renderIntervalMs) return;
    _lastRenderMs = elapsedMs;
    log.output.write('\r${_frame(elapsedMs)}\x1B[K');
    if (showElapsed) {
      _timer ??= Timer.periodic(const Duration(seconds: 1), (timer) {
        try {
          _report();
        } on Object {
          timer.cancel();
        }
      });
    }
  }

  int _lastEventPercent = -1;
  int _lastEventMs = -250;
  bool _emittedComplete = false;

  void _emitProgress(LogEvents sink, {bool done = false}) {
    final known = total > 0;
    final percent = known ? (_current * 100 ~/ total).clamp(0, 100) : -1;
    final elapsedMs = _stopwatch.elapsedMilliseconds;
    if (done) {
      if (_emittedComplete) return;
    } else {
      if (known && percent == _lastEventPercent) return;
      if (!known && elapsedMs - _lastEventMs < 250) return;
    }
    _lastEventPercent = percent;
    _lastEventMs = elapsedMs;
    final fraction = done ? 1.0 : (known ? percent / 100 : null);
    if (fraction == 1.0) _emittedComplete = true;
    sink.event('progress', {
      'label': label,
      'fraction': fraction,
      'current': _current,
      'total': known ? total : null,
      'unit': unit.name,
    });
  }

  void _logNextDecile() {
    if (total <= 0) return;
    final percent = (_current * 100 ~/ total).clamp(0, 100);
    if (percent ~/ 10 <= _lastLoggedDecile) return;
    _lastLoggedDecile = percent ~/ 10;
    final detail =
        '$percent%  ${_format(_current)} / ${_format(total)}'
        '${_note.isEmpty ? '' : '  $_note'}';
    log.logStatus('$_glyph$label ${log.dim(detail)}');
  }

  String _frame(int elapsedMs, {bool complete = false}) {
    final columns = log.output.terminalColumns;
    final buf = StringBuffer();
    var width = 0;
    void write(String plain, [String? styled]) {
      buf.write(styled ?? plain);
      width += plain.length;
    }

    final rate = elapsedMs > 0 ? _current * 1000 ~/ elapsedMs : 0;
    final amount = total > 0
        ? '  ${_format(_current)} / ${_format(total)}'
        : '  ${_format(_current)}';
    final speed = '  ${_format(rate)}/s';
    final clock = showElapsed ? '  ${Step.formatElapsed(elapsed)}' : '';
    final room = columns - 1;
    if (room >= 7) write('  ', complete ? log.glyph.ok : _glyph);
    if (width + label.length + (total > 0 ? 14 : 1) <= room) {
      write('$label ');
    }
    if (total > 0) {
      final percent = (_current * 100 ~/ total).clamp(0, 100);
      final available = room - width - 5;
      if (available > 0) {
        final amountWidth = 5 + 2 * _format(total).length.clamp(7, 24);
        var reserved = 0;
        for (final extra in [if (showElapsed) 8, amountWidth, 11]) {
          if (available - reserved - extra < 8) break;
          reserved += extra;
        }
        final barWidth = (available - reserved).clamp(1, _barWidth);
        final filled = (_current * barWidth ~/ total).clamp(0, barWidth);
        write(
          '━' * barWidth,
          '${complete ? log.ansi.green : log.ansi.cyan}${'━' * filled}${log.ansi.none}'
          '${log.dim('─' * (barWidth - filled))}',
        );
      }
      if (room - width >= 4) write('$percent%'.padLeft(available > 0 ? 5 : 4));
    }
    for (final extra in [
      clock,
      amount,
      if (_note.isNotEmpty) '  $_note',
      speed,
    ]) {
      if (width + extra.length > room) break;
      write(extra, log.dim(extra));
    }
    return buf.toString();
  }

  String _format(int amount) =>
      unit == ProgressUnit.bytes ? formatBytes(amount) : formatCount(amount);

  static String formatBytes(int n) {
    if (n < 1024) return '$n B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    var value = n / 1024;
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unit]}';
  }

  static String formatCount(int n) => n.toString().replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => ',',
  );
}
