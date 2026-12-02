// studio: 050 — `xcross sim devices [--json]` (T-M2-176, P7-S-2): the device
// profiles as the simulator itself lists them (C-53), not a copy.
@internal
library;

import 'dart:convert';

import 'package:args/command_runner.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/sim/sim_locator.dart';
import 'package:xcross/src/shared/sim/sim_run.dart';

/// Asks the simulator for its device list (the composition root wires the
/// locator, the window starter and the data folder).
@internal
typedef SimDevicesQuery =
    Future<Map<String, Object?>> Function({String? simHome, String? simData});

/// `xcross sim …`: the simulator on this PC.
@internal
final class SimCommand extends Command<void> {
  SimCommand({
    required SimDevicesQuery devices,
    required void Function(String) write,
  }) {
    addSubcommand(SimDevicesCommand(devices: devices, write: write));
  }

  @override
  String get name => 'sim';

  @override
  String get description =>
      "The simulator on this PC (first stage): runs your app's iOS release "
      'build without an iPhone.';
}

/// `xcross sim devices [--json]`.
@internal
final class SimDevicesCommand extends Command<void> {
  SimDevicesCommand({
    required SimDevicesQuery devices,
    required void Function(String) write,
  }) : _devices = devices,
       _write = write {
    argParser
      ..addFlag(
        'json',
        negatable: false,
        help: 'Print one sim_devices JSON line.',
      )
      ..addOption(
        'sim-home',
        help:
            'Development: the simulator head folder (else '
            '${SimLocator.homeVariable}, then the engine bundle).',
      )
      ..addOption(
        'sim-data',
        help: "The simulator's data folder (else ${SimLocator.dataVariable}).",
      );
  }

  final SimDevicesQuery _devices;
  final void Function(String) _write;

  @override
  String get name => 'devices';

  @override
  String get description =>
      'List the device profiles of the simulator, as the simulator reports '
      'them.';

  @override
  String get invocation => 'xcross sim devices [--json]';

  @override
  Future<void> run() async {
    final results = argResults!;
    if (results.rest.isNotEmpty) usageException('No arguments expected.');
    final Map<String, Object?> answer;
    try {
      answer = await _devices(
        simHome: results.option('sim-home'),
        simData: results.option('sim-data'),
      );
    } on SimUnavailable catch (error) {
      throw XcrossCommandError(error.message, exitCode: 5);
    } on SimRunFailed catch (error) {
      throw XcrossCommandError(error.message, exitCode: error.exitCode);
    }
    final devices = [
      for (final device in answer['devices'] as List? ?? const [])
        if (device is Map<String, Object?>) device,
    ];
    if (results.flag('json')) {
      final document = {
        'v': 1,
        'type': 'sim_devices',
        'devices': devices,
        'features': answer['features'] ?? const <String>[],
        'current': answer['current'],
        'note': answer['note'],
        'source': 'simulator',
      };
      _write('${jsonEncode(document)}\n');
      return;
    }
    final out = StringBuffer();
    for (final device in devices) {
      final notVerified = device['notVerified'];
      out.writeln(
        '${device['id']}  ${device['label'] ?? device['id']}  '
        'iOS ${device['os'] ?? '?'}'
        '${notVerified is List && notVerified.isNotEmpty ? '  (${notVerified.length} fields not verified on a phone)' : ''}',
      );
    }
    if (answer['note'] case final String note) out.writeln(note);
    _write(out.toString());
  }
}
