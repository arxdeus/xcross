// studio: 050 — `xcross flutter run --sim` (T-M2-061): a release build of
// the project, or a given bundle, goes to the simulator; debug and profile
// are refused with a plain message until the debug path exists (M2b).
import 'dart:convert';

import 'package:args/command_runner.dart';
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/flutter_run_command.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/shared/cli/sim/sim_command.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/models/pack_result.dart';
import 'package:xcross/src/shared/sim/sim_run.dart';

import 'runtime_fixture.dart';

void main() {
  const pack = PackResult(
    outputPath: '/p/build/xcross-ios/A.app',
    bundleId: 'a.b',
  );

  late List<String> events;
  late List<SimRunRequest> runs;
  setUp(() {
    events = [];
    runs = [];
  });

  CommandRunner<void> runner() {
    final application = testApplication();
    return CommandRunner<void>('xcross', 'test')..addCommand(
      FlutterRunCommand.withSeams(
        application.runtime,
        application.pymd,
        sockets: application.sockets,
        pack: (options) async {
          events.add('pack:${options.buildMode.name}');
          return pack;
        },
        runDevice:
            ({
              required pack,
              required selector,
              required mode,
              required launchProfile,
            }) async => events.add('device'),
        runSim: (request) async {
          events.add('sim');
          runs.add(request);
        },
      ),
    );
  }

  test('T-M2-061 --sim builds the project in release mode and runs that '
      'bundle; no iPhone is looked for', () async {
    await runner().run(['run', '--sim', 'A']);
    expect(events, ['pack:${FlutterBuildMode.release.name}', 'sim']);
    expect(runs.single.app, pack.outputPath);
    expect(runs.single.device, 'A');
  });

  test('XCROSS_EVENTS=ndjson gives simulator runs ownership of stdout', () {
    final application = testApplication(
      environment: {'XCROSS_EVENTS': 'ndjson'},
    );
    final commandRunner = XcrossCli.buildRunner(
      application,
      configTerminal: TestTerminal(),
    );
    expect(
      XcrossCli.ownsMachineStdout(
        ['flutter', 'run', '--sim', 'A'],
        commandRunner,
        simulatorEvents: true,
      ),
      isTrue,
    );
  });

  test('T-M2-061 --release --sim is the same run', () async {
    await runner().run(['run', '--release', '--sim', 'B']);
    expect(events, ['pack:release', 'sim']);
    expect(runs.single.device, 'B');
  });

  test('T-M2-061 --use-application-binary runs the given bundle without a '
      'build', () async {
    await runner().run([
      'run',
      '--sim',
      'A',
      '--use-application-binary',
      '/apps/xs_phone.app',
    ]);
    expect(events, ['sim']);
    expect(runs.single.app, '/apps/xs_phone.app');
  });

  for (final mode in ['--debug', '--profile']) {
    test('P7-AC-1(M2b) T-M2-061 $mode is refused with a plain message, before '
        'any build', () async {
      await expectLater(
        runner().run(['run', mode, '--sim', 'A']),
        throwsA(
          isA<UsageException>().having(
            (e) => e.message,
            'message',
            'The simulator runs release builds for now. Debug (hot reload) '
                'and profile builds come in a later version. Remove $mode.',
          ),
        ),
      );
      expect(events, isEmpty);
    });
  }

  test('T-M2-061 --sim with an iPhone selector, a bad id or a relative '
      'binary is a usage error', () async {
    for (final args in [
      ['run', '--sim', 'A', '--udid', 'U1'],
      ['run', '--sim', 'A', '--usb'],
      ['run', '--sim', 'a b'],
      ['run', '--sim', 'A', '--use-application-binary', 'rel/x.app'],
      ['run', '--use-application-binary', '/x.app'],
    ]) {
      await expectLater(
        runner().run(args),
        throwsA(isA<UsageException>()),
        reason: args.join(' '),
      );
    }
    expect(events, isEmpty);
  });

  test('P7-S-2 T-M2-176 sim devices --json prints one sim_devices line with '
      "the simulator's own profiles", () async {
    final out = StringBuffer();
    final runner = CommandRunner<void>('xcross', 'test')
      ..addCommand(
        SimCommand(
          write: out.write,
          devices: ({simHome, simData}) async {
            events.add('query:$simHome:$simData');
            return {
              'devices': [
                {
                  'id': 'A',
                  'label': 'iPhone 15 Pro Max profile (A)',
                  'os': '27.2.1',
                },
                {'id': 'B', 'label': 'iPhone X profile (B)', 'os': '16.7.16'},
              ],
              'features': ['real-sim'],
              'current': 'A',
              'note': 'first stage',
            };
          },
        ),
      );
    await runner.run(['sim', 'devices', '--json', '--sim-home', r'D:\h']);
    final lines = const LineSplitter().convert(out.toString());
    expect(lines, hasLength(1));
    final json = jsonDecode(lines.single) as Map<String, Object?>;
    expect(json['v'], 1);
    expect(json['type'], 'sim_devices');
    expect(json['source'], 'simulator');
    expect(
      [for (final d in json['devices']! as List) (d as Map)['id']],
      ['A', 'B'],
    );
    expect(events, [r'query:D:\h:null']);

    out.clear();
    await runner.run(['sim', 'devices']);
    expect(
      out.toString(),
      contains('A  iPhone 15 Pro Max profile (A)  iOS 27.2.1'),
    );
  });
}
