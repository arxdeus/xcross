// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/logging/ndjson_events.dart';
import 'package:cli_kit/shared/progress/progress.dart';
import 'package:test/test.dart';

import 'support/log_output.dart';

void main() {
  late List<int> bytes;
  late NdjsonEvents events;
  late Log log;

  setUp(() {
    bytes = [];
    events = NdjsonEvents(bytes.addAll);
    log = Log(output: events.logOutput, events: events);
  });

  List<Map<String, Object?>> decoded() => [
    for (final line in const LineSplitter().convert(utf8.decode(bytes)))
      (jsonDecode(line) as Map).cast<String, Object?>(),
  ];

  test('only ndjson format enables event mode', () {
    expect(NdjsonEvents.fromFormat(null, bytes.addAll), isNull);
    expect(NdjsonEvents.fromFormat('text', bytes.addAll), isNull);
    expect(NdjsonEvents.fromFormat(' NDJSON ', bytes.addAll), isNotNull);
  });

  test('writes ASCII NDJSON for messages, steps, progress, and raw output', () {
    log
      ..logInfo('Version', '1.0.7')
      ..logWarn(
        '[build.asset_catalog_skipped] Assets.xcassets was not compiled.\n'
        'hint: Install AssetKit.',
      );
    final step = log.beginStep('Compiling Runner')..log('swiftc ✓\n');
    step.done();
    final bar = ProgressBar('Downloading engine', log: log, total: 2);
    bar
      ..update(1)
      ..finish();
    log.output.stdout('raw tool line ✓');
    log.output.write('partial line');
    events.event('artifact', {'kind': 'ipa', 'path': '/work/app.x.ipa'});

    final lines = const LineSplitter().convert(utf8.decode(bytes));
    expect(lines, isNotEmpty);
    for (final line in lines) {
      expect(line.codeUnits.every((unit) => unit < 0x7f), isTrue, reason: line);
    }
    final all = decoded();
    expect(all.first, {
      'v': 1,
      'type': 'log',
      'level': 'info',
      'message': 'Version: 1.0.7',
    });
    expect(all.firstWhere((event) => event['type'] == 'warning'), {
      'v': 1,
      'type': 'warning',
      'code': 'build.asset_catalog_skipped',
      'message': 'Assets.xcassets was not compiled.',
      'hint': 'Install AssetKit.',
    });
    expect(
      all
          .where((event) => event['type'] == 'step')
          .map((event) => event['status']),
      ['start', 'done'],
    );
    expect(all.any((event) => event['type'] == 'progress'), isTrue);
    expect(all.any((event) => event['message'] == 'raw tool line ✓'), isTrue);
    final partialIndex = all.indexWhere(
      (event) => event['message'] == 'partial line',
    );
    final artifactIndex = all.indexWhere(
      (event) => event['type'] == 'artifact',
    );
    expect(partialIndex, greaterThanOrEqualTo(0));
    expect(
      partialIndex,
      lessThan(artifactIndex),
      reason: 'structured events flush partial log output before emitting',
    );
  });

  test('progress bar failure emits an error event in NDJSON', () {
    final bar = ProgressBar('Downloading SDK', log: log, total: 10);
    bar
      ..update(5)
      ..fail('[download.failed] network reset\nhint: Retry.');
    expect(decoded().last, {
      'v': 1,
      'type': 'error',
      'code': 'download.failed',
      'message': 'network reset',
      'hint': 'Retry.',
    });
  });

  test('parses coded messages and strips ANSI escapes', () {
    expect(
      NdjsonEvents.parseCoded(
        'warning: [install.no_app] No app found.\n  hint: Build it.',
      ),
      (code: 'install.no_app', message: 'No app found.', hint: 'Build it.'),
    );
    expect(NdjsonEvents.stripAnsi('\x1B[32m✓\x1B[0m ok'), '✓ ok');
  });

  test('plain logging still writes human output', () {
    final output = RecordingLogOutput();
    Log(output: output)
      ..logStatus('status')
      ..logWarn('careful');
    expect(output.lines, ['status']);
    expect(output.errors, [' careful']);
  });
}
