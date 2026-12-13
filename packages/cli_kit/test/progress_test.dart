// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/logging/ndjson_events.dart';
import 'package:cli_kit/shared/progress/progress.dart';
import 'package:test/test.dart';

import 'support/log_output.dart';

void main() {
  test('plain progress reports deciles and finishes exactly once', () {
    final output = RecordingLogOutput();
    final log = Log(output: output);
    final progress = ProgressBar(
      'Extract',
      log: log,
      total: 100,
      unit: ProgressUnit.items,
    );
    progress.update(1);
    progress.update(2);
    progress.update(15);
    progress.note = 'files';
    progress.update(100);
    progress.finish();
    progress.finish();
    progress.fail();
    expect(output.lines, hasLength(4));
    expect(output.lines.first, contains('1%'));
    expect(output.lines[2], contains('100%'));
    expect(output.lines.last, contains('100'));
  });

  test('progress interrupts only the owning session step', () {
    final log = Log(output: RecordingLogOutput());
    final other = Log(output: RecordingLogOutput());
    final first = log.beginStep('First');
    final second = other.beginStep('Second');
    final progress = ProgressBar('Transfer', log: log);
    expect(log.activeStep, isNull);
    expect(other.activeStep, same(second));
    progress.finish();
    first.done();
    second.done();
  });

  test('terminal rendering uses injected width and clears on failure', () {
    final output = RecordingLogOutput(supportsAnsi: true);
    final progress = ProgressBar(
      'Transfer',
      log: Log(output: output),
      total: 100,
    );
    progress.update(25);
    expect(output.writes.single, contains('25%'));
    progress.fail('failed');
    expect(output.writes.last, '\r\x1B[K');
    expect(output.lines.single, contains('✗'));
    final count = output.writes.length;
    progress.update(80);
    progress.note = 'late';
    expect(output.writes, hasLength(count));
  });

  test('unknown totals suppress plain updates until final report', () {
    final output = RecordingLogOutput();
    final progress = ProgressBar('Transfer', log: Log(output: output));
    progress.add(1536);
    expect(output.lines, isEmpty);
    progress.finish();
    expect(output.lines.single, contains('1.5 KB'));
  });

  test(
    'upload bar reserves room for bytes and speed and paints the last byte',
    () {
      final output = RecordingLogOutput(supportsAnsi: true);
      final log = Log(output: output);
      final bar = ProgressBar(
        'Upload IPA',
        log: log,
        total: 10000,
        glyph: log.glyph.upload,
      );
      bar.update(9999);
      final first = NdjsonEvents.stripAnsi(output.writes.first);
      expect(first, contains('↑ Upload IPA'));
      expect(first, contains('99%'));
      expect(first, contains('━─'));
      expect(first, contains('KB / '));
      expect(first, contains('/s'));
      bar.update(10000);
      expect(output.writes.last, contains('100%'));
      bar.finish();
      expect(output.writes.last, '\r\x1B[K');
    },
  );

  test('narrow progress frames stay on one row and keep the percentage', () {
    for (final columns in [8, 16, 24, 32, 48, 80]) {
      final output = RecordingLogOutput(
        supportsAnsi: true,
        terminalColumns: columns,
      );
      final bar = ProgressBar(
        'Upload IPA',
        log: Log(output: output),
        total: 100,
      );
      bar.update(71);
      final frame = NdjsonEvents.stripAnsi(output.writes.single).substring(1);
      expect(frame.length, lessThan(columns), reason: '$columns: $frame');
      expect(frame, contains('71%'));
      bar.finish();
    }
  });

  test(
    'timed progress refreshes between acknowledgements and retains the final bar',
    () async {
      final output = RecordingLogOutput(supportsAnsi: true);
      final log = Log(output: output);
      final bar = ProgressBar(
        'Upload IPA',
        log: log,
        total: 1024,
        showElapsed: true,
        glyph: log.glyph.upload,
      );
      addTearDown(bar.fail);
      bar.update(0);
      final first = output.writes.single;
      await Future<void>.delayed(const Duration(milliseconds: 1150));
      expect(output.writes.last, isNot(first));
      expect(output.writes.last, contains('0%'));
      bar.update(1024);
      bar.finish();
      final line = NdjsonEvents.stripAnsi(output.lines.single);
      expect(line, startsWith('✓ Upload IPA ━'));
      expect(line, contains('100%'));
      expect(line, contains('1.0 KB'));
      expect(line, isNot(contains('\r')));
      expect(line.length, lessThan(output.terminalColumns));
    },
  );

  test('formatters remain pure', () {
    expect(ProgressBar.formatBytes(1023), '1023 B');
    expect(ProgressBar.formatBytes(1536), '1.5 KB');
    expect(ProgressBar.formatBytes(1024 * 1024), '1.0 MB');
    expect(ProgressBar.formatCount(12431), '12,431');
  });
}
