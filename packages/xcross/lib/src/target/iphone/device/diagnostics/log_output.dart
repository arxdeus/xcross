// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:meta/meta.dart';
import 'package:xcross/src/target/iphone/device/diagnostics/syslog_entry.dart';

/// Why a push-preset line is highlighted.
@internal
enum Highlight { registration, delivery, error }

/// A log entry ready to print: the parsed entry, the (masked) message and an
/// optional highlight.
@internal
final class DeviceLogEvent {
  const DeviceLogEvent({
    required this.entry,
    required this.message,
    this.highlight,
  });

  final SyslogEntry entry;
  final String message;
  final Highlight? highlight;

  /// NDJSON `devicelog` event.
  Map<String, Object?> toJson() => {
    'v': 1,
    'type': 'devicelog',
    'time': entry.time,
    'process': entry.process,
    'pid': entry.pid,
    'subsystem': entry.subsystem,
    'category': entry.category,
    'level': entry.level,
    'message': message,
    'highlight': highlight?.name,
  };

  /// `HH:MM:SS.mmm process[pid] L message`, `★`-prefixed when highlighted.
  String toHumanLine() {
    final clock = _clock(entry.time);
    final letter = entry.level.isEmpty ? '?' : entry.level[0].toUpperCase();
    final star = highlight == null ? '' : '★ ';
    return '$star$clock ${entry.process}[${entry.pid}] $letter $message';
  }

  static final _clockPattern = RegExp(r'^(\d{2}:\d{2}:\d{2})(?:\.(\d+))?');

  /// `HH:MM:SS.mmm` from `YYYY-MM-DDTHH:MM:SS.ffffff`; the input otherwise.
  static String _clock(String time) {
    final t = time.indexOf('T');
    if (t < 0) return time;
    final tail = time.substring(t + 1);
    final match = _clockPattern.firstMatch(tail);
    if (match == null) return tail;
    final hms = match[1]!;
    final frac = match[2];
    if (frac == null) return hms;
    return '$hms.${frac.padRight(3, '0').substring(0, 3)}';
  }
}

/// One NDJSON line: compact JSON, every code unit above 0x7e escaped, LF.
@internal
String ndjsonLine(Map<String, Object?> event) {
  final text = jsonEncode(event);
  final out = StringBuffer();
  for (final unit in text.codeUnits) {
    if (unit > 0x7e) {
      out
        ..write(r'\u')
        ..write(unit.toRadixString(16).padLeft(4, '0'));
    } else {
      out.writeCharCode(unit);
    }
  }
  out.write('\n');
  return out.toString();
}
