// studio: 050 — a simulator window in memory, answering like the real one
// (`sim-prototype\studio-link`, lines recorded in studio-ui\evidence).
import 'dart:async';
import 'dart:convert';

import 'package:xcross/src/shared/sim/sim_bridge.dart';
import 'package:xcross/src/shared/sim/sim_window.dart';

/// The planted fault the tests run with: `SIM_PLANT=ack-early dart test
/// test/sim` must fail (the tests catch it).
SimPlant plantFrom(Map<String, String> environment) =>
    environment['SIM_PLANT'] == 'ack-early' ? SimPlant.ackEarly : SimPlant.none;

/// The real window's `devices` answer for profiles A and B (C-53), trimmed to
/// the fields the CLI and Studio read plus every geometry field.
const realDevicesAnswer = <String, Object?>{
  'devices': [
    {
      'id': 'A',
      'label': 'iPhone 15 Pro Max profile (A)',
      'machine': 'iPhone16,2',
      'os': '27.2.1',
      'build': '24B156',
      'darwin': '25.0.0',
      'board': 'D84AP',
      'points': [430, 932],
      'pixels': [1290, 2796],
      'scale': 3,
      'safeAreaPortrait': [59, 0, 34, 0],
      'safeAreaLandscape': [0, 59, 21, 59],
      'cornerRadius': 55,
      'cutout': 'island',
      'maxFps': 120,
      'ramBytes': 8589934592,
      'cpuCount': 6,
      'locale': 'en_GB@rg=egzzzz',
      'language': 'en-GB',
      'keyboardLetters': [300, 200],
      'keyboardPads': [260, 200],
      'notVerified': ['insets_portrait', 'corner_radius', 'max_fps'],
    },
    {
      'id': 'B',
      'label': 'iPhone X profile (B)',
      'machine': 'iPhone10,3',
      'os': '16.7.16',
      'build': null,
      'points': [375, 812],
      'scale': 3,
      'cutout': 'notch',
      'notVerified': ['machine', 'build', 'pt_w'],
    },
  ],
  'current': 'A',
  'features': ['real-sim'],
  'note': "Prototype: your app's iOS build, first stage; not an iPhone",
};

final class FakeSimWindow implements SimWindowProcess {
  FakeSimWindow({this.pid = 4242, this.autoReady = true}) {
    // Like the real window: sim_ready is the first line its reader sees.
    _out = StreamController<String>.broadcast(
      onListen: () {
        if (!autoReady) return;
        scheduleMicrotask(
          () => send({
            'v': 1,
            'type': 'sim_ready',
            'instance': 0,
            'protocol': 1,
            'device': 'A',
          }),
        );
      },
    );
  }

  @override
  final int pid;
  final bool autoReady;

  late final StreamController<String> _out;
  final _exit = Completer<int>();

  /// Every line the bridge wrote to the window, decoded.
  final List<Map<String, Object?>> received = [];

  /// Answers commands by name; return null to answer nothing yet.
  Map<String, Object?>? Function(Map<String, Object?> command)? onCommand;

  bool inputClosed = false;
  bool killed = false;

  /// When the window gets end of input: what it does (default: exits 0).
  void Function()? onInputClosed;

  @override
  Stream<String> get lines => _out.stream;

  void send(Map<String, Object?> event) => _out.add(jsonEncode(event));

  void sendRaw(String line) => _out.add(line);

  /// The window's `ack` for [command].
  void ack(Map<String, Object?> command, [Map<String, Object?>? result]) =>
      send({
        'v': 1,
        'type': 'ack',
        'id': command['id'],
        'cmd': command['cmd'],
        'ok': true,
        'result': result ?? const <String, Object?>{},
      });

  void refuse(
    Map<String, Object?> command,
    String code,
    String message, [
    String? action,
  ]) => send({
    'v': 1,
    'type': 'sim_error',
    'id': command['id'],
    'code': code,
    'message': message,
    'action': ?action,
  });

  void exit(int code) {
    if (_exit.isCompleted) return;
    _exit.complete(code);
    unawaited(_out.close());
  }

  @override
  void writeLine(String line) {
    if (inputClosed) return;
    final command = (jsonDecode(line) as Map).cast<String, Object?>();
    received.add(command);
    final answer = onCommand?.call(command);
    if (answer != null) scheduleMicrotask(() => ack(command, answer));
  }

  @override
  Future<void> closeInput() async {
    inputClosed = true;
    (onInputClosed ?? () => exit(0))();
  }

  @override
  Future<int> get exitCode => _exit.future;

  @override
  void kill() {
    killed = true;
    exit(-1);
  }
}

/// Lets queued microtasks and stream events run.
Future<void> settle() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
