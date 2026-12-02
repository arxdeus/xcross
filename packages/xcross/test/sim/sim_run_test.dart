// studio: 050 — `xcross flutter run --sim` and `xcross sim devices` against a
// simulator window in memory (C-58, C-59; T-M2-061, T-M2-176).
import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:xcross/src/shared/sim/sim_locator.dart';
import 'package:xcross/src/shared/sim/sim_run.dart';

import 'fake_sim_window.dart';

void main() {
  const install = SimInstall(
    window: r'D:\sim\sim-window2.exe',
    home: r'D:\sim',
    layout: 'prototype',
  );
  const request = SimRunRequest(
    app: r'D:\apps\xs_phone.app',
    device: 'A',
    dataFolder: r'D:\data',
    background: true,
  );

  late FakeSimWindow window;
  late List<(String, Map<String, Object?>)> events;
  late List<List<String>> starts;

  SimSessionRunner runner() => SimSessionRunner(
    install: install,
    start: (exe, arguments) async {
      starts.add([exe, ...arguments]);
      return window;
    },
    event: (type, fields) => events.add((type, fields)),
    plant: plantFrom(Platform.environment),
  );

  setUp(() {
    window = FakeSimWindow();
    events = [];
    starts = [];
  });

  List<String> types() => [for (final (t, _) in events) t];

  test('P7-S-2 T-M2-176 sim devices lists profiles A and B as the simulator '
      'answers them, then closes the window', () async {
    window.onCommand = (c) => c['cmd'] == 'devices' ? realDevicesAnswer : null;
    final answer = await runner().devices(dataFolder: r'D:\data');
    expect(starts.single, [
      r'D:\sim\sim-window2.exe',
      '--control',
      'stdio',
      '--no-activate',
      '--data-dir',
      r'D:\data',
    ]);
    final devices = answer['devices']! as List;
    expect([for (final d in devices) (d as Map)['id']], ['A', 'B']);
    final a = devices.first as Map;
    for (final field in [
      'machine',
      'os',
      'build',
      'points',
      'pixels',
      'scale',
      'safeAreaPortrait',
      'safeAreaLandscape',
      'cornerRadius',
      'cutout',
      'maxFps',
      'keyboardLetters',
      'notVerified',
    ]) {
      expect(a.containsKey(field), isTrue, reason: field);
    }
    expect(answer['features'], contains('real-sim'));
    expect(window.inputClosed, isTrue);
    expect(events, isEmpty, reason: 'the list is quiet');
  });

  test('T-M2-061 a release run: run is sent once with mode release, events '
      'flow, Studio commands go through, stop ends it', () async {
    final input = StreamController<String>();
    window.onCommand = (c) {
      if (c['cmd'] == 'run') {
        // As the real window: the run's ack first, then sim_started.
        Future<void>.delayed(Duration.zero, () {
          window
            ..send({'v': 1, 'type': 'sim_started', 'device': 'A', 'pid': 9})
            ..send({'v': 1, 'type': 'sim_first_frame', 'ms': 2300});
        });
        return {
          'pid': 9,
          'launch': {
            'notices': ['The PlugIns folder is left out.'],
          },
        };
      }
      if (c['cmd'] == 'stop') {
        scheduleMicrotask(
          () => window.send({
            'v': 1,
            'type': 'sim_exited',
            'code': 0,
            'reason': 'stopped',
            'hashSame': true,
          }),
        );
        return {'reason': 'stopped'};
      }
      return null;
    };
    final done = runner().run(request, input: input.stream);
    await settle();
    final run = window.received.single;
    expect(run['cmd'], 'run');
    expect(run['args'], {
      'app': r'D:\apps\xs_phone.app',
      'device': 'A',
      'mode': 'release',
    });
    input.add('{"v":1,"id":1,"cmd":"stop"}');
    await done;
    expect(types(), [
      'sim_ready',
      'notice',
      'sim_started',
      'sim_first_frame',
      'sim_exited',
      'sim_ack',
    ]);
    expect(window.inputClosed, isTrue, reason: 'the window closes after it');
    await input.close();
  });

  test('P7-AC-3 C-58 a refused run: sim_error with code, sentence and action, '
      'exit code 5, the window closed', () async {
    window.onCommand = (c) {
      if (c['cmd'] == 'run') {
        scheduleMicrotask(
          () => window.refuse(
            c,
            'sim.not_flutter',
            'This app has no Flutter.framework.',
            'Build the app with xcross flutter build.',
          ),
        );
      }
      return null;
    };
    await expectLater(
      runner().run(request, input: const Stream.empty()),
      throwsA(
        isA<SimRunFailed>()
            .having((e) => e.exitCode, 'exitCode', 5)
            .having((e) => e.code, 'code', 'sim.not_flutter')
            .having(
              (e) => e.message,
              'message',
              '[sim.not_flutter] This app has no Flutter.framework.\n'
                  'hint: Build the app with xcross flutter build.',
            ),
      ),
    );
    final error = events.firstWhere((e) => e.$1 == 'sim_error').$2;
    expect(error['action'], 'Build the app with xcross flutter build.');
    expect(window.inputClosed, isTrue);
  });

  test('C-59 Studio has gone (end of input): the window input is closed, the '
      'app stops, the run ends quietly', () async {
    final input = StreamController<String>();
    window
      ..onCommand = ((c) => c['cmd'] == 'run' ? {'pid': 9} : null)
      ..onInputClosed = () {
        window
          ..send({'v': 1, 'type': 'sim_exited', 'code': 0, 'reason': 'closed'})
          ..exit(0);
      };
    final done = runner().run(request, input: input.stream);
    await settle();
    await input.close();
    await done;
    expect(types().last, 'sim_exited');
  });

  test('P7-S-5 the window ends by itself: sim_exited with reason error and a '
      'plain failure; nothing hangs', () async {
    window.onCommand = (c) => c['cmd'] == 'run' ? {'pid': 9} : null;
    // Studio's input stays open; the window goes.
    final done = runner().run(
      request,
      input: StreamController<String>().stream,
    );
    await settle();
    window.exit(101);
    await expectLater(
      done,
      throwsA(
        isA<SimRunFailed>().having((e) => e.code, 'code', 'sim.window_ended'),
      ),
    );
    expect(events.last.$1, 'sim_exited');
    expect(events.last.$2['reason'], 'error');
  });

  test('P7-S-5 the app crashes: the run ends with a plain failure naming the '
      'reason', () async {
    window.onCommand = (c) {
      if (c['cmd'] == 'run') {
        scheduleMicrotask(
          () => window.send({
            'v': 1,
            'type': 'sim_exited',
            'code': 134,
            'reason': 'crashed',
            'text': 'The app stopped with a fault.',
          }),
        );
        return {'pid': 9};
      }
      return null;
    };
    await expectLater(
      runner().run(request, input: StreamController<String>().stream),
      throwsA(
        isA<SimRunFailed>()
            .having((e) => e.code, 'code', 'sim.app_ended')
            .having((e) => e.sentence, 'sentence', contains('crashed')),
      ),
    );
  });

  test('a window that never says sim_ready is a plain failure', () async {
    window = FakeSimWindow(autoReady: false);
    final quick = SimSessionRunner(
      install: install,
      start: (_, _) async => window,
      event: (_, _) {},
      readyTimeout: const Duration(milliseconds: 20),
    );
    await expectLater(
      quick.run(request, input: const Stream.empty()),
      throwsA(
        isA<SimRunFailed>().having((e) => e.code, 'code', 'sim.window_failed'),
      ),
    );
  });

  test('a terminal line for each event a person needs', () {
    expect(
      simDescribe('sim_first_frame', {'ms': 2300}),
      'First frame after 2300 ms.',
    );
    expect(
      simDescribe('sim_error', {'message': 'Refused.', 'action': 'Do this.'}),
      'Refused. Do this.',
    );
    expect(simDescribe('sim_state', {}), isNull);
  });
}
