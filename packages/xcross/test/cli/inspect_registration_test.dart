// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:args/command_runner.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/shared/cli/basic/inspect_command.dart';
import 'package:xcross/src/shared/cli/internal/xcross_runner.dart';

import '../log_fixture.dart';
import 'runtime_fixture.dart';

@internal
final class EchoTraceCommand extends Command<void> {
  EchoTraceCommand(this._run);

  final void Function() _run;

  @override
  String get name => 'probe';

  @override
  String get description => 'Probe verbose state.';

  @override
  void run() => _run();
}

void main() {
  final runner = XcrossCli.buildRunner(
    testApplication(),
    configTerminal: TestTerminal(),
  );

  test('the top-level runner registers inspect and all subcommands', () {
    final inspect = runner.commands['inspect']!;
    expect(inspect, isA<InspectCommand>());
    expect(
      runner.argParser.parse(['inspect', 'devices']).command?.command?.name,
      'devices',
    );
    expect(
      runner.argParser.parse(['inspect', 'project']).command?.command?.name,
      'project',
    );
    expect(
      runner.argParser.parse(['inspect', 'logs']).command?.command?.name,
      'logs',
    );
    expect(
      runner.argParser
          .parse(['inspect', 'crash', 'list'])
          .command
          ?.command
          ?.command
          ?.name,
      'list',
    );
    expect(
      runner.argParser
          .parse(['inspect', 'crash', 'pull'])
          .command
          ?.command
          ?.command
          ?.name,
      'pull',
    );
  });

  test('inspect --json owns stdout; the plain summary does not', () {
    expect(
      XcrossCli.ownsMachineStdout(['inspect', 'app.ipa', '--json'], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout([
        '-v',
        'inspect',
        'app.ipa',
        '--json',
      ], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout(['inspect', 'app.ipa'], runner),
      isFalse,
    );
  });

  test('inspect devices --json owns stdout', () {
    expect(
      XcrossCli.ownsMachineStdout([
        'inspect',
        'devices',
        '--watch',
        '--json',
      ], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout([
        '-v',
        'inspect',
        'devices',
        '--json',
      ], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout(['inspect', 'devices', '--watch'], runner),
      isFalse,
    );
  });

  test('inspect project --json owns stdout', () {
    expect(
      XcrossCli.ownsMachineStdout(['inspect', 'project', '--json'], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout([
        '-v',
        'inspect',
        'project',
        '--json',
      ], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout(['inspect', 'project'], runner),
      isFalse,
    );
  });

  test(
    'inspect logs and crash list --json own stdout; crash pull does not',
    () {
      expect(
        XcrossCli.ownsMachineStdout(['inspect', 'logs', '--json'], runner),
        isTrue,
      );
      expect(
        XcrossCli.ownsMachineStdout([
          '-v',
          'inspect',
          'logs',
          '--json',
        ], runner),
        isTrue,
      );
      expect(XcrossCli.ownsMachineStdout(['inspect', 'logs'], runner), isFalse);
      expect(
        XcrossCli.ownsMachineStdout([
          'inspect',
          'crash',
          'list',
          '--json',
        ], runner),
        isTrue,
      );
      expect(
        XcrossCli.ownsMachineStdout([
          '-v',
          'inspect',
          'crash',
          'list',
          '--json',
        ], runner),
        isTrue,
      );
      expect(
        XcrossCli.ownsMachineStdout(['inspect', 'crash', 'list'], runner),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdout([
          'inspect',
          'crash',
          'pull',
          '--latest',
        ], runner),
        isFalse,
      );
    },
  );

  test(
    'parent inspect --json does not leak machine stdout ownership into subcommands',
    () {
      expect(
        XcrossCli.ownsMachineStdout([
          'inspect',
          '--json',
          'crash',
          'pull',
          '--latest',
        ], runner),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdout(['inspect', '--json', 'crash'], runner),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdout([
          'inspect',
          '--json',
          'crash',
          'list',
        ], runner),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdout(['inspect', '--json', 'devices'], runner),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdout(['inspect', '--json', 'project'], runner),
        isFalse,
      );
      expect(
        XcrossCli.ownsMachineStdout(['inspect', '--json', 'logs'], runner),
        isFalse,
      );
    },
  );

  test(
    'global -v does not enable verbose stdout tracing when machine stdout is owned',
    () async {
      final machineLog = testLog();
      final machineRunner =
          XcrossRunner(
            machineLog,
            'xcross',
            'test',
            ownsMachineStdout: (_) => true,
          )..addCommand(
            EchoTraceCommand(() {
              machineLog.logTrace('[pymobiledevice3] running: usbmux list');
              machineLog.output.write('{"ok":true}\n');
            }),
          );
      await machineRunner.run(['-v', 'probe']);
      expect(machineLog.isVerbose, isFalse);
      final machineOutput = (machineLog.output as TestLogOutput).messages;
      expect(machineOutput, ['{"ok":true}\n']);
      expect(jsonDecode(machineOutput.join()), {'ok': true});

      final humanLog = testLog();
      final humanRunner =
          XcrossRunner(
            humanLog,
            'xcross',
            'test',
            ownsMachineStdout: (_) => false,
          )..addCommand(
            EchoTraceCommand(() {
              humanLog.logTrace('[pymobiledevice3] running: usbmux list');
            }),
          );
      await humanRunner.run(['-v', 'probe']);
      expect(humanLog.isVerbose, isTrue);
      expect(
        (humanLog.output as TestLogOutput).messages,
        contains(contains('[pymobiledevice3] running: usbmux list')),
      );
    },
  );

  test(
    'XcrossCli.run with -v and inspect project --json keeps stdout valid JSON',
    () async {
      final application = testApplication(
        environment: const {'XCROSS_NO_UPDATE_CHECK': '1'},
      );
      final code = await XcrossCli.run(
        ['-v', 'inspect', 'project', '--json'],
        application,
        configTerminal: TestTerminal(),
      );
      expect(code, 0);
      expect(application.runtime.log.isVerbose, isFalse);
      final messages =
          (application.runtime.log.output as TestLogOutput).messages;
      expect(() => jsonDecode(messages.join()), returnsNormally);
    },
  );
}
