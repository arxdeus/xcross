// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/progress/progress.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';

import 'support/log_output.dart';

/// Records what [Log] hands to its observer.
@internal
final class RecordingLogEvents implements LogEvents {
  final calls = <String>[];
  final events = <Map<String, Object?>>[];

  @override
  void flush() {}

  @override
  void message(LogEventLevel level, String message) =>
      calls.add('${level.name}:$message');

  @override
  void stepStarted(String label) => calls.add('start:$label');

  @override
  void stepOutput(String label, String line) =>
      calls.add('output:$label:$line');

  @override
  void stepFinished(
    String label, {
    required bool ok,
    required String message,
    required Duration elapsed,
  }) => calls.add('${ok ? 'done' : 'failed'}:$label:$message');

  @override
  void event(String type, Map<String, Object?> fields) =>
      events.add({'type': type, ...fields});
}

void main() {
  late RecordingLogOutput output;
  late RecordingLogEvents events;
  late Log log;

  setUp(() {
    output = RecordingLogOutput(supportsAnsi: true);
    events = RecordingLogEvents();
    log = Log(output: output, events: events);
  });

  test('messages go to the observer without terminal padding', () {
    log
      ..logStatus('status')
      ..logInfo('Device', 'Phone')
      ..logInfo('Version:', '1.0.7')
      ..logInfo('Plain')
      ..logDone('Built', '1.2s')
      ..logDone('Finished')
      ..logWarn('[build.x] careful\n  hint: fix it')
      ..logError('broken')
      ..logTrace('hidden unless verbose');
    expect(events.calls, [
      'info:status',
      'info:Device: Phone',
      'info:Version: 1.0.7',
      'info:Plain',
      'info:Built (1.2s)',
      'info:Finished',
      'warn:[build.x] careful\n  hint: fix it',
      'error:broken',
    ]);
    expect(output.lines, isEmpty);
    expect(output.errors, isEmpty);
    expect(output.writes, isEmpty);

    log
      ..setVerbose()
      ..logTrace('detail');
    expect(events.calls.last, 'trace:detail');
  });

  test('steps flush buffered partial lines on done and fail', () async {
    final step = log.beginStep('Compiling')..log('line 1\nline 2\npart');
    step.done();
    log.beginStep('Linking')
      ..log('trailing error')
      ..fail('Linking failed');
    await expectLater(
      log.logStep<void>('Signing', () async => throw StateError('no')),
      throwsStateError,
    );
    expect(events.calls, [
      'start:Compiling',
      'output:Compiling:line 1',
      'output:Compiling:line 2',
      'output:Compiling:part',
      'done:Compiling:Compiling',
      'start:Linking',
      'output:Linking:trailing error',
      'failed:Linking:Linking failed',
      'start:Signing',
      'failed:Signing:Signing',
    ]);
    expect(output.writes, isEmpty, reason: 'no spinner frames');
  });

  test('interrupting messages and stopStep do not drop step output', () {
    final step = log.beginStep('Building')..log('before\n');
    log.logWarn('careful');
    log.logStatus('note');
    expect(log.activeStep, same(step));
    step.log('after warn\n');
    log.stopStep();
    step.log('after stop');
    step.done();
    expect(events.calls, [
      'start:Building',
      'output:Building:before',
      'warn:careful',
      'info:note',
      'output:Building:after warn',
      'output:Building:after stop',
      'done:Building:Building',
    ]);
  });

  test('progress bars emit fractions without duplicating 1.0 on finish', () {
    final bar = ProgressBar('Downloading engine', log: log, total: 200);
    for (var i = 0; i <= 200; i++) {
      bar.update(i);
    }
    bar.finish();
    final progress = [
      for (final e in events.events)
        if (e['type'] == 'progress') e,
    ];
    expect(progress.first, {
      'type': 'progress',
      'label': 'Downloading engine',
      'fraction': 0.0,
      'current': 0,
      'total': 200,
      'unit': 'bytes',
    });
    expect(progress.length, 101, reason: '0..100 % with no duplicate 1.0');
    expect(progress.last['fraction'], 1.0);
    expect(output.writes, isEmpty);
  });

  test('progress bar finish emits 1.0 when total was not yet reached', () {
    final partial = ProgressBar('Unpacking', log: log, total: 100);
    partial
      ..update(50)
      ..finish();
    final partialProgress = [
      for (final e in events.events)
        if (e['type'] == 'progress') e,
    ];
    expect(partialProgress.map((e) => e['fraction']), [0.5, 1.0]);

    events.events.clear();
    final unknown = ProgressBar('Streaming', log: log);
    unknown
      ..update(42)
      ..finish();
    final unknownProgress = [
      for (final e in events.events)
        if (e['type'] == 'progress') e,
    ];
    expect(unknownProgress.map((e) => e['fraction']), [null, 1.0]);
  });

  test('progress bar fail emits an error event in event mode', () {
    final bar = ProgressBar('Downloading engine', log: log, total: 100);
    bar
      ..update(20)
      ..fail('Download failed');
    expect(events.calls, ['error:Download failed']);

    events.calls.clear();
    ProgressBar('Downloading SDK', log: log).fail();
    expect(events.calls, ['error:Downloading SDK']);
  });

  test('without an observer the human output is unchanged', () {
    final plain = RecordingLogOutput();
    Log(output: plain)
      ..logStatus('status')
      ..logWarn('careful');
    expect(plain.lines, ['status']);
    expect(plain.errors, [' careful']);
  });
}
