// studio: 050 — where the simulator's window program is (T-M2-061).
//
// Development locator: until packaging puts the simulator inside the engine
// bundle (P7-S-1), the simulator is a build of the prototype head
// (`sim-prototype\studio-link`, or a copy of its run-time parts), named by
// `--sim-home <folder>` or `XCROSS_SIM_HOME`. The planned bundle place is
// `<engine root>\libexec\sim\sim-window2.exe` (next to the other helpers of
// the install layout, `bin\..\libexec`); it is looked at already, so the
// locator needs no change when the bundle ships it.
@internal
library;

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// The window program of the simulator and where it was found.
@internal
@immutable
final class SimInstall {
  const SimInstall({
    required this.window,
    required this.home,
    required this.layout,
  });

  /// `sim-window2.exe`.
  final String window;

  /// The folder that holds the window and `engine\` (the prototype head or
  /// `libexec\sim` of the bundle).
  final String home;

  /// `prototype` (a head named by `--sim-home` / `XCROSS_SIM_HOME`) or
  /// `bundle` (inside the engine install).
  final String layout;
}

/// Why the simulator cannot be used here: a C-58 style refusal with one
/// sentence and one action.
@internal
final class SimUnavailable implements Exception {
  const SimUnavailable(this.code, this.sentence, this.action);

  final String code;
  final String sentence;
  final String action;

  /// `[code] sentence` plus a `hint:` line, as the runner prints errors (the
  /// NDJSON writer turns it into an `error` event with `code` and `hint`).
  String get message => '[$code] $sentence\nhint: $action';

  @override
  String toString() => message;
}

/// Finds the simulator (development locator, see the library comment).
@internal
final class SimLocator {
  SimLocator({
    required this.fileSystem,
    required this.paths,
    required this.environment,
    required this.executable,
    required this.supported,
    this.homeOption,
  });

  /// Environment variable naming a prototype head (development).
  static const homeVariable = 'XCROSS_SIM_HOME';

  /// Environment variable naming the simulator's data folder (device data,
  /// window settings); tests point it at a folder of their own.
  static const dataVariable = 'XCROSS_SIM_DATA';

  /// `1`: the window opens without taking the focus (tests on a shared PC).
  static const backgroundVariable = 'XCROSS_SIM_BACKGROUND';

  static const windowName = 'sim-window2.exe';

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final Map<String, String> environment;

  /// The running xcross executable (for the bundle place).
  final String executable;

  /// Whether the simulator can run on this host at all (Windows only for now;
  /// decided by the composition root).
  final bool supported;

  /// `--sim-home <folder>`, which wins over [homeVariable].
  final String? homeOption;

  /// The window program, or throws [SimUnavailable].
  SimInstall locate() {
    if (!supported) {
      throw const SimUnavailable(
        'sim.host_unsupported',
        'The simulator runs on Windows for now.',
        'Use a Windows PC, or run on a connected iPhone without --sim.',
      );
    }
    final named = _nonEmpty(homeOption) ?? _nonEmpty(environment[homeVariable]);
    if (named != null) {
      final home = paths.normalize(paths.absolute(named));
      for (final window in [
        paths.join(home, windowName),
        paths.join(home, 'shell', 'target', 'release', windowName),
      ]) {
        if (_hasEngine(home) && fileSystem.file(window).existsSync()) {
          return SimInstall(window: window, home: home, layout: 'prototype');
        }
      }
      throw SimUnavailable(
        'sim.not_installed',
        'There is no simulator build in $home.',
        'Point --sim-home or $homeVariable at a simulator head that has '
            '$windowName and engine\\build\\engrun.exe.',
      );
    }
    final bin = paths.dirname(executable);
    final bundled = paths.join(paths.dirname(bin), 'libexec', 'sim');
    final window = paths.join(bundled, windowName);
    if (fileSystem.file(window).existsSync() && _hasEngine(bundled)) {
      return SimInstall(window: window, home: bundled, layout: 'bundle');
    }
    throw const SimUnavailable(
      'sim.not_installed',
      'This engine does not have the simulator inside it yet.',
      'For development, point --sim-home or $homeVariable at a simulator '
          'head.',
    );
  }

  /// The simulator's data folder: `--sim-data`, [dataVariable], or
  /// `<cacheRoot>\xcross\sim`.
  String dataFolder({required String cacheRoot, String? option}) {
    final named = _nonEmpty(option) ?? _nonEmpty(environment[dataVariable]);
    return named != null
        ? paths.normalize(paths.absolute(named))
        : paths.join(cacheRoot, 'xcross', 'sim');
  }

  /// Whether the window should open without taking the focus.
  bool get background => environment[backgroundVariable]?.trim() == '1';

  bool _hasEngine(String home) => fileSystem
      .file(paths.join(home, 'engine', 'build', 'engrun.exe'))
      .existsSync();

  static String? _nonEmpty(String? value) {
    final text = value?.trim();
    return text == null || text.isEmpty ? null : text;
  }
}
