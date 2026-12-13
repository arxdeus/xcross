// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:meta/meta.dart';

/// A crash report file name: `<Process>-YYYY-MM-DD-HHMMSS[.NNNN].ips[.synced]`.
@internal
final class CrashName {
  const CrashName({
    required this.name,
    required this.process,
    required this.time,
    String? path,
  }) : path = path ?? '/$name';

  static final _pattern = RegExp(
    r'^(.+)-(\d{4})-(\d{2})-(\d{2})-(\d{2})(\d{2})(\d{2})(?:\.\d+)?\.ips(?:\.synced)?$',
  );

  /// Parses a `crash ls` entry (leading `/` and folders allowed); null for
  /// folders and non-report files.
  static CrashName? tryParse(String entry) {
    final trimmed = entry.trim();
    final name = trimmed.split('/').last;
    final match = _pattern.firstMatch(name);
    if (match == null) return null;
    return CrashName(
      name: name,
      path: trimmed.startsWith('/') ? trimmed : '/$trimmed',
      process: match[1]!,
      time:
          '${match[2]}-${match[3]}-${match[4]}T${match[5]}:${match[6]}:${match[7]}',
    );
  }

  final String name;

  /// Path on the device (`/Retired/<name>` once iOS has retired it).
  final String path;
  final String process;

  /// `YYYY-MM-DDTHH:MM:SS` (device-local).
  final String time;

  /// Newest first, with report name as deterministic tie-breaker.
  static int newestFirst(CrashName a, CrashName b) {
    final byTime = b.time.compareTo(a.time);
    return byTime != 0 ? byTime : a.name.compareTo(b.name);
  }
}

/// What a crash report says (`.ips`: JSON header line + JSON body).
@internal
final class CrashReportSummary {
  const CrashReportSummary({
    required this.exceptionType,
    required this.signal,
    required this.frames,
  });

  factory CrashReportSummary.fromIps(String text) {
    final newline = text.indexOf('\n');
    final body = newline < 0 ? '' : text.substring(newline + 1);
    Object? json;
    try {
      json = jsonDecode(body);
    } on FormatException {
      json = null;
    }
    if (json is! Map) {
      return const CrashReportSummary(
        exceptionType: null,
        signal: null,
        frames: [],
      );
    }
    final exception = json['exception'];
    final images = json['usedImages'];
    final threads = json['threads'];
    final faulting = json['faultingThread'];
    final frames = <String>[];
    if (threads is List &&
        faulting is int &&
        faulting >= 0 &&
        faulting < threads.length) {
      final thread = threads[faulting];
      final list = thread is Map ? thread['frames'] : null;
      if (list is List) {
        for (final frame in list.take(5)) {
          if (frame is! Map) continue;
          final index = frame['imageIndex'];
          final image =
              images is List &&
                  index is int &&
                  index >= 0 &&
                  index < images.length
              ? images[index]
              : null;
          final imageName = image is Map ? '${image['name'] ?? '?'}' : '?';
          final symbol = frame['symbol'];
          frames.add(
            symbol is String
                ? '$imageName  $symbol'
                : '$imageName  +${frame['imageOffset'] ?? '?'}',
          );
        }
      }
    }
    return CrashReportSummary(
      exceptionType: exception is Map ? _string(exception['type']) : null,
      signal: exception is Map ? _string(exception['signal']) : null,
      frames: frames,
    );
  }

  static String? _string(Object? value) => value is String ? value : null;

  final String? exceptionType;
  final String? signal;

  /// Top frames of the faulting thread: `image  symbol` or `image  +offset`.
  final List<String> frames;
}
