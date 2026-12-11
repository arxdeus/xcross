// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/composition/native_host.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/logging/ndjson_events.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory temp;

  setUpAll(() {
    temp = Directory.systemTemp.createTempSync('xcross_process_events_test_');
  });

  tearDownAll(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  List<String> script(String name, String body) {
    final file = File(p.join(temp.path, '$name.dart'))
      ..writeAsStringSync("import 'dart:io';\nvoid main() {\n$body\n}\n");
    return [file.path];
  }

  Future<
    ({
      ProcessRunner<PlatformHostInterface> runner,
      Log log,
      List<int> eventBytes,
      List<int> rawStdout,
      List<int> rawStderr,
      Future<void> Function() close,
    })
  >
  createRunner({bool verbose = false}) async {
    final eventBytes = <int>[];
    final rawStdout = <int>[];
    final rawStderr = <int>[];
    final outController = StreamController<List<int>>();
    final errController = StreamController<List<int>>();
    outController.stream.listen(rawStdout.addAll);
    errController.stream.listen(rawStderr.addAll);
    final outSink = IOSink(outController.sink);
    final errSink = IOSink(errController.sink);

    final events = NdjsonEvents(eventBytes.addAll);
    final log = Log(output: events.logOutput, verbose: verbose, events: events);
    final runner = ProcessRunner(
      detectPlatformHost(),
      log: log,
      stdinStream: const Stream.empty(),
      stdoutSink: outSink,
      stderrSink: errSink,
    );
    return (
      runner: runner,
      log: log,
      eventBytes: eventBytes,
      rawStdout: rawStdout,
      rawStderr: rawStderr,
      close: () async {
        await outSink.close();
        await errSink.close();
        await outController.close();
        await errController.close();
      },
    );
  }

  List<Map<String, Object?>> decodeEvents(List<int> bytes) => [
    for (final line in const LineSplitter().convert(utf8.decode(bytes)))
      (jsonDecode(line) as Map).cast<String, Object?>(),
  ];

  test(
    'verbose runTool inside an active step routes output to step events',
    () async {
      final h = await createRunner(verbose: true);
      addTearDown(h.close);

      final step = h.log.beginStep('Compiling');
      await h.runner.runTool(
        Platform.resolvedExecutable,
        script(
          'verbose_step',
          "stdout.writeln('out line');\nstderr.writeln('err line');",
        ),
      );
      step.done();

      expect(h.rawStdout, isEmpty);
      expect(h.rawStderr, isEmpty);
      final events = decodeEvents(h.eventBytes);
      final stepLines = events
          .where((e) => e['type'] == 'log' && e['step'] == 'Compiling')
          .map((e) => e['message'])
          .toList();
      expect(stepLines, containsAll(['out line', 'err line']));
    },
  );

  test(
    'verbose runTool and captureAndEcho without a step route through log output',
    () async {
      final h = await createRunner(verbose: true);
      addTearDown(h.close);

      await h.runner.runTool(
        Platform.resolvedExecutable,
        script(
          'verbose_no_step',
          "stdout.writeln('tool out');\nstderr.writeln('tool err');",
        ),
      );
      await h.runner.runChecked(
        Platform.resolvedExecutable,
        script(
          'capture_echo',
          "stdout.write('echo out');\nstderr.write('echo err');",
        ),
        captureAndEcho: true,
      );

      expect(h.rawStdout, isEmpty);
      expect(h.rawStderr, isEmpty);
      final events = decodeEvents(h.eventBytes);
      expect(
        events,
        containsAll([
          {
            'v': 1,
            'type': 'log',
            'level': 'info',
            'message': 'tool out',
            'stream': 'stdout',
          },
          {
            'v': 1,
            'type': 'log',
            'level': 'info',
            'message': 'tool err',
            'stream': 'stderr',
          },
          {
            'v': 1,
            'type': 'log',
            'level': 'info',
            'message': 'echo out',
            'stream': 'stdout',
          },
          {
            'v': 1,
            'type': 'log',
            'level': 'info',
            'message': 'echo err',
            'stream': 'stderr',
          },
        ]),
      );
    },
  );

  test(
    'captureAndEcho inside an active step routes through the active step',
    () async {
      final h = await createRunner();
      addTearDown(h.close);

      final step = h.log.beginStep('Building SwiftPM');
      await h.runner.runChecked(
        Platform.resolvedExecutable,
        script('capture_echo_step', "stdout.writeln('swift build ok');"),
        captureAndEcho: true,
      );
      step.done();

      expect(h.rawStdout, isEmpty);
      expect(h.rawStderr, isEmpty);
      final events = decodeEvents(h.eventBytes);
      expect(
        events,
        contains(
          equals({
            'v': 1,
            'type': 'log',
            'level': 'trace',
            'message': 'swift build ok',
            'step': 'Building SwiftPM',
          }),
        ),
      );
    },
  );
}
