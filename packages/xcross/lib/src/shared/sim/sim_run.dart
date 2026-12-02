// studio: 050 — `xcross flutter run --sim` and `xcross sim devices` (C-58,
// C-59; T-M2-061, T-M2-176).
@internal
library;

import 'dart:async';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/sim/sim_bridge.dart';
import 'package:xcross/src/shared/sim/sim_locator.dart';
import 'package:xcross/src/shared/sim/sim_window.dart';

/// A run the simulator refused before any app code ran (C-58), or a run that
/// ended badly. [exitCode] 5 is a refusal, as the simulator's own programs
/// use it.
@internal
final class SimRunFailed implements Exception {
  const SimRunFailed(
    this.code,
    this.sentence,
    this.action, {
    this.exitCode = 1,
  });

  final String code;
  final String sentence;
  final String? action;
  final int exitCode;

  /// `[code] sentence` plus a `hint:` line (an `error` event with code and
  /// hint in NDJSON mode).
  String get message =>
      '[$code] $sentence${action == null ? '' : '\nhint: $action'}';

  @override
  String toString() => message;
}

/// What to run.
@internal
@immutable
final class SimRunRequest {
  const SimRunRequest({
    required this.app,
    required this.device,
    required this.dataFolder,
    this.background = false,
  });

  /// The app's iOS build: an `.app` folder or an `.ipa`, full path.
  final String app;

  /// The device profile id (`A`, `B`; C-53).
  final String device;

  /// The simulator's data folder (`--data-dir` of the window).
  final String dataFolder;

  /// Open the window without taking the focus.
  final bool background;
}

/// Talks to the simulator window for one command of the CLI.
@internal
final class SimSessionRunner {
  SimSessionRunner({
    required this.install,
    required this.start,
    required this.event,
    this.plant = SimPlant.none,
    this.readyTimeout = const Duration(seconds: 30),
    this.runTimeout = const Duration(seconds: 120),
  });

  final SimInstall install;
  final SimWindowStarter start;

  /// Writes the CLI's NDJSON events.
  final SimEmit event;
  final SimPlant plant;
  final Duration readyTimeout;
  final Duration runTimeout;

  /// The simulator's device profiles, as the simulator lists them (C-53):
  /// the `devices` answer (`devices`, `features`, `current`, `note`, ...).
  Future<Map<String, Object?>> devices({
    required String dataFolder,
    bool background = true,
  }) async {
    final bridge = await _open(dataFolder, background, quiet: true);
    try {
      final answer = await bridge.request('devices');
      if (!answer.ok) {
        throw SimRunFailed(
          answer.code!,
          answer.message!,
          answer.action ?? 'Check the simulator build.',
        );
      }
      return answer.result!;
    } finally {
      await bridge.close();
    }
  }

  /// Runs [request] until the app's run ends ([SimBridge.exited]), the window
  /// ends, or [input] ends (Studio has gone) or [interrupts] fires.
  ///
  /// [input] carries Studio's commands, one per line.
  Future<void> run(
    SimRunRequest request, {
    required Stream<String> input,
    Stream<void> interrupts = const Stream.empty(),
  }) async {
    final bridge = await _open(request.dataFolder, request.background);
    final answer = await bridge.request(
      'run',
      args: {'app': request.app, 'device': request.device, 'mode': 'release'},
      timeout: runTimeout,
    );
    if (!answer.ok) {
      event('sim_error', {
        'code': answer.code,
        'message': answer.message,
        'action': answer.action,
      });
      await bridge.close();
      throw SimRunFailed(
        answer.code!,
        answer.message!,
        answer.action,
        exitCode: 5,
      );
    }
    final launch = answer.result!['launch'];
    if (launch is Map && launch['notices'] is List) {
      for (final notice in launch['notices'] as List) {
        if (notice is String) event('notice', {'message': notice});
      }
    }
    final stop = Completer<void>();
    final inputs = input.listen(
      bridge.onStudioLine,
      onDone: () => stop.isCompleted ? null : stop.complete(),
      onError: (Object _) {},
    );
    final signals = interrupts.listen((_) {
      if (!stop.isCompleted) stop.complete();
    });
    Map<String, Object?>? exited;
    try {
      await Future.any<void>([
        bridge.exited.then((fields) => exited = fields),
        bridge.gone,
        stop.future,
      ]);
    } finally {
      await inputs.cancel();
      await signals.cancel();
    }
    // Studio has gone or Ctrl+C: closing the window's input stops the app.
    final windowCode = await bridge.close();
    exited ??= await bridge.exited.timeout(
      Duration.zero,
      onTimeout: () => const {},
    );
    if (exited!.isEmpty) {
      if (stop.isCompleted) return;
      event('sim_exited', {
        'code': windowCode,
        'reason': 'error',
        'text': 'The simulator window ended.',
      });
      throw SimRunFailed(
        'sim.window_ended',
        'The simulator window ended (exit code $windowCode).',
        'Run the app again.',
      );
    }
    final reason = exited!['reason'];
    if (reason == 'stopped' || reason == 'closed') return;
    final text = exited!['text'];
    throw SimRunFailed(
      'sim.app_ended',
      'The app ended in the simulator: $reason'
          '${text is String && text != reason ? ' ($text)' : ''}.',
      'Run the app again.',
    );
  }

  Future<SimBridge> _open(
    String dataFolder,
    bool background, {
    bool quiet = false,
  }) async {
    final SimWindowProcess window;
    try {
      window = await start(
        install.window,
        simWindowArguments(dataFolder: dataFolder, background: background),
      );
    } on Object catch (error) {
      throw SimRunFailed(
        'sim.window_failed',
        'The simulator window could not be started: $error',
        'Check the simulator build in ${install.home}.',
      );
    }
    final bridge = SimBridge(
      window: window,
      event: quiet ? (_, _) {} : event,
      plant: plant,
    )..attach();
    final ready = await Future.any<Object?>([
      bridge.ready,
      bridge.gone,
    ]).timeout(readyTimeout, onTimeout: () => null);
    if (ready is! Map) {
      await bridge.close(grace: const Duration(seconds: 1));
      throw SimRunFailed(
        'sim.window_failed',
        'The simulator window did not start.',
        'Check the simulator build in ${install.home}.',
      );
    }
    return bridge;
  }
}

/// A line for a person at a terminal (no `XCROSS_EVENTS=ndjson`), or null
/// for events that only programs need.
@internal
String? simDescribe(String type, Map<String, Object?> fields) {
  switch (type) {
    case 'sim_ready':
      return 'The simulator window is open.';
    case 'sim_started':
      return 'Started ${fields['app'] ?? 'the app'} in the simulator '
          '(profile ${fields['device']}, engine process ${fields['pid']}). '
          'Keys: q stop, o rotate, a light/dark, s screenshot, h home, l lock, '
          'm memory warning.';
    case 'sim_first_frame':
      return 'First frame after ${fields['ms']} ms.';
    case 'sim_ack':
      return '${fields['cmd']}: done.';
    case 'sim_error':
      final action = fields['action'];
      return '${fields['message']}${action is String ? ' $action' : ''}';
    case 'sim_screenshot':
      return 'Screenshot: ${fields['path']}';
    case 'sim_exited':
      return 'The app ended in the simulator (${fields['reason']}).';
    case 'notice':
      return '${fields['message']}';
  }
  return null;
}
