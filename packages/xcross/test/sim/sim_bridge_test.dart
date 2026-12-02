// studio: 050 — the CLI between Studio and the simulator window (C-59,
// T-M2-157): acknowledgements after the window applied a command, damaged
// messages never end the run, events keep their names.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:test/test.dart';
import 'package:xcross/src/shared/sim/sim_bridge.dart';

import 'fake_sim_window.dart';

void main() {
  late FakeSimWindow window;
  late List<(String, Map<String, Object?>)> events;
  late SimBridge bridge;

  setUp(() {
    window = FakeSimWindow();
    events = [];
    bridge = SimBridge(
      window: window,
      event: (type, fields) => events.add((type, fields)),
      plant: plantFrom(Platform.environment),
    )..attach();
  });

  List<Map<String, Object?>> of(String type) => [
    for (final (t, fields) in events)
      if (t == type) fields,
  ];

  test('P7-AC-47 a Studio command is acknowledged only after the window '
      "applied it, with Studio's own id", () async {
    await settle();
    bridge.onStudioLine(
      '{"v":1,"id":"studio-7","cmd":"rotate","args":{"dir":"left"}}',
    );
    await settle();
    final forwarded = window.received.single;
    expect(forwarded['cmd'], 'rotate');
    expect(forwarded['args'], {'dir': 'left'});
    expect(forwarded['id'], isA<int>(), reason: 'the CLI numbers its own');
    expect(of('sim_ack'), isEmpty, reason: 'nothing before the window answers');

    window.ack(forwarded, {
      'orientation': 'landscape_right',
      'viewSize': [932, 430],
    });
    await settle();
    final ack = of('sim_ack').single;
    expect(ack['id'], 'studio-7');
    expect(ack['cmd'], 'rotate');
    expect((ack['result']! as Map)['orientation'], 'landscape_right');
  });

  test('P7-AC-47 a refusal of the window reaches Studio as sim_error with its '
      'id, code, message and action', () async {
    await settle();
    bridge.onStudioLine('{"v":1,"id":3,"cmd":"rotate","args":{"dir":"left"}}');
    await settle();
    window.refuse(
      window.received.single,
      'sim.not_supported',
      'This phone does not turn its screen upside down.',
      'Rotate right.',
    );
    await settle();
    final error = of('sim_error').single;
    expect(error['id'], 3);
    expect(error['code'], 'sim.not_supported');
    expect(error['action'], 'Rotate right.');
    expect(of('sim_ack'), isEmpty);
  });

  test('C-59 window events are forwarded under their own names; sim_ready '
      'gets the window process id; unknown types are left out', () async {
    await settle();
    window
      ..send({
        'v': 1,
        'type': 'sim_started',
        'instance': 1,
        'device': 'A',
        'pid': 77,
        'engineHash': 'abc',
        'app': 'Xs Testapp',
      })
      ..send({'v': 1, 'type': 'sim_first_frame', 'instance': 1, 'ms': 3186})
      ..send({
        'v': 1,
        'type': 'sim_state',
        'device': 'A',
        'run': 'running',
        'orientation': 'portrait',
        'appearance': 'dark',
      })
      ..send({'v': 1, 'type': 'sim_screenshot', 'path': r'D:\x\a.png'})
      ..send({'v': 1, 'type': 'not_known_yet', 'x': 1})
      ..send({
        'v': 1,
        'type': 'sim_exited',
        'code': 0,
        'reason': 'stopped',
        'hashSame': true,
      });
    await settle();
    expect(
      [for (final (t, _) in events) t],
      [
        'sim_ready',
        'sim_started',
        'sim_first_frame',
        'sim_state',
        'sim_screenshot',
        'sim_exited',
      ],
    );
    expect(of('sim_ready').single['windowPid'], 4242);
    expect(of('sim_started').single['pid'], 77);
    expect(of('sim_started').single.containsKey('type'), isFalse);
    expect(of('sim_started').single.containsKey('v'), isFalse);
    expect(of('sim_exited').single['reason'], 'stopped');
    expect(await bridge.exited, containsPair('hashSame', true));
    expect(bridge.state['appearance'], 'dark');
  });

  test('P7-AC-32 damaged and wrong messages each get one sim_error and the '
      'run goes on', () async {
    await settle();
    for (final line in [
      'not json at all',
      '{"v":1,"id":1,"cmd":',
      '[1,2,3]',
      '{"v":1,"cmd":"rotate"}',
      '{"v":2,"id":1,"cmd":"rotate"}',
      '{"v":1,"id":1,"cmd":"run","args":{"app":"x"}}',
      '{"v":1,"id":1,"cmd":"erase"}',
      '{"v":1,"id":1,"cmd":"rotate","args":[1]}',
      '{"v":1,"id":${'9' * 70},"cmd":"rotate"}',
      '{"v":1,"id":"${'x' * 65}","cmd":"rotate"}',
      '{"v":1,"id":1,"cmd":"${'x' * 70000}"}',
    ]) {
      bridge.onStudioLine(line);
    }
    await settle();
    expect(of('sim_error'), hasLength(11));
    expect(window.received, isEmpty, reason: 'nothing bad reaches the window');
    expect(of('sim_error').last['code'], 'sim.too_large');
    expect(
      of('sim_error')[5]['code'],
      'sim.unknown_command',
      reason: 'run belongs to the CLI',
    );
    bridge.onStudioLine('{"v":1,"id":2,"cmd":"state"}');
    await settle();
    expect(window.received.single['cmd'], 'state');
  });

  test('P7-AC-32 random damage to valid commands never throws; every line '
      'gets at most one answer and the bridge still forwards', () async {
    await settle();
    final count = int.tryParse(Platform.environment['SIM_FUZZ'] ?? '') ?? 20000;
    final random = Random(20261202);
    const good = [
      '{"v":1,"id":1,"cmd":"rotate","args":{"dir":"left"}}',
      '{"v":1,"id":"a","cmd":"text_size","args":{"size":"large"}}',
      '{"v":1,"id":3,"cmd":"lock","args":{"on":true}}',
      '{"v":1,"id":4,"cmd":"appearance"}',
    ];
    final stopwatch = Stopwatch()..start();
    for (var i = 0; i < count; i++) {
      final bytes = utf8.encode(good[random.nextInt(good.length)]).toList();
      switch (random.nextInt(5)) {
        case 0:
          for (var k = 0; k < 1 + random.nextInt(4); k++) {
            final at = random.nextInt(bytes.length);
            bytes[at] ^= 1 << random.nextInt(8);
          }
        case 1:
          bytes.removeRange(random.nextInt(bytes.length), bytes.length);
        case 2:
          bytes.insertAll(random.nextInt(bytes.length), [
            for (var k = 0; k < 1 + random.nextInt(20); k++)
              random.nextInt(256),
          ]);
        case 3:
          bytes
            ..clear()
            ..addAll([
              for (var k = 0; k < 1 + random.nextInt(200); k++)
                random.nextInt(256),
            ]);
        default:
          final depth = 1 + random.nextInt(300);
          bytes
            ..clear()
            ..addAll(utf8.encode('${'[' * depth}1${']' * depth}'));
      }
      bridge.onStudioLine(utf8.decode(bytes, allowMalformed: true));
    }
    await settle();
    final answers = of('sim_error').length;
    expect(answers + window.received.length, lessThanOrEqualTo(count));
    bridge.onStudioLine('{"v":1,"id":"after","cmd":"state"}');
    await settle();
    expect(window.received.last['cmd'], 'state');
    // ignore: avoid_print
    print(
      'fuzz: $count damaged lines in ${stopwatch.elapsedMilliseconds} ms: '
      '$answers sim_error, ${window.received.length - 1} still valid commands '
      'forwarded',
    );
  });

  test('C-59 when the window ends, every waiting command gets sim_error and '
      'later commands are refused', () async {
    await settle();
    bridge
      ..onStudioLine('{"v":1,"id":1,"cmd":"rotate","args":{"dir":"left"}}')
      ..onStudioLine('{"v":1,"id":2,"cmd":"home"}');
    await settle();
    window.exit(3);
    await settle();
    expect(await bridge.gone, 3);
    expect([for (final e in of('sim_error')) e['id']], [1, 2]);
    bridge.onStudioLine('{"v":1,"id":9,"cmd":"state"}');
    await settle();
    expect(of('sim_error').last['code'], 'sim.not_running');
    expect(of('sim_ack'), isEmpty);
  });

  test('T-M2-157 terminal keys: q stops, o turns the phone and back', () async {
    await settle();
    bridge.onStudioLine('o');
    window.send({
      'v': 1,
      'type': 'sim_state',
      'orientation': 'landscape_right',
    });
    await settle();
    bridge
      ..onStudioLine('o')
      ..onStudioLine('q')
      ..onStudioLine('zzz');
    await settle();
    expect(
      [for (final c in window.received) '${c['cmd']} ${jsonEncode(c['args'])}'],
      ['rotate {"dir":"left"}', 'rotate {"to":"portrait"}', 'stop null'],
    );
    expect(of('sim_error').single['code'], 'sim.bad_request');
  });

  test("C-59 the CLI's own requests are answered by id and never reach "
      'Studio as sim_ack', () async {
    window.onCommand = (command) =>
        command['cmd'] == 'devices' ? realDevicesAnswer : null;
    await settle();
    final answer = await bridge.request('devices');
    expect(answer.ok, isTrue);
    expect(
      [for (final d in answer.result!['devices']! as List) (d as Map)['id']],
      ['A', 'B'],
    );
    expect(of('sim_ack'), isEmpty);
    final late = bridge.request(
      'state',
      timeout: const Duration(milliseconds: 10),
    );
    expect((await late).code, 'sim.timeout');
  });
}
