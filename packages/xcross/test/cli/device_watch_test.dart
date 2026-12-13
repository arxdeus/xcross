// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';

import 'package:args/command_runner.dart';
import 'package:dart_mobile_device/host/shared/usbmux_listen.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:test/test.dart';
import 'package:xcross/src/target/iphone/cli/basic/device_watch.dart';
import 'package:xcross/src/target/iphone/cli/basic/devices_command.dart';

const _phone = Device(
  name: 'Test Phone',
  udid: '00008020-001A2B3C4D5E6F70',
  type: ConnectionType.usb,
);
const _wifiPhone = Device(
  name: 'Wi-Fi Phone',
  udid: '00008020-1111222233334444',
  type: ConnectionType.wifi,
);

void main() {
  late List<StreamController<UsbmuxEvent>> sessions;
  late List<Device> connected;
  late List<List<String>> snapshots;
  late List<String> notices;
  late Completer<void> stop;

  setUp(() {
    sessions = [];
    connected = [];
    snapshots = [];
    notices = [];
    stop = Completer<void>();
  });

  Stream<UsbmuxEvent> listen() {
    final controller = StreamController<UsbmuxEvent>();
    sessions.add(controller);
    return controller.stream;
  }

  DeviceWatch watch({Duration refreshInterval = const Duration(seconds: 5)}) =>
      DeviceWatch(
        listen: listen,
        list: () async => List.of(connected),
        onSnapshot: (devices) =>
            snapshots.add([for (final d in devices) d.name]),
        onNotice: notices.add,
        debounce: const Duration(milliseconds: 10),
        retry: const Duration(milliseconds: 20),
        refreshInterval: refreshInterval,
      );

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 40));

  Future<void> waitUntil(
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!predicate()) {
      if (DateTime.now().isAfter(deadline)) break;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  test(
    'takes an initial snapshot and updates after attach and detach',
    () async {
      final running = watch().run(stop.future);
      await waitUntil(() => snapshots.isNotEmpty);
      expect(snapshots, [<String>[]]);

      connected.add(_phone);
      sessions.single.add(
        UsbmuxAttached(5, udid: _phone.udid, connectionType: 'USB'),
      );
      await waitUntil(() => snapshots.last.isNotEmpty);
      expect(snapshots.last, ['Test Phone']);

      sessions.single.add(const UsbmuxDetached(5));
      await waitUntil(() => snapshots.last.isEmpty);
      expect(snapshots.last, isEmpty);
      stop.complete();
      await running;
      await Future.wait([for (final session in sessions) session.close()]);
    },
  );

  test('reports a service outage once and reconnects', () async {
    final running = watch().run(stop.future);
    await waitUntil(() => snapshots.isNotEmpty);
    sessions.single.addError(const UsbmuxUnavailable('closed'));
    await waitUntil(() => notices.isNotEmpty && snapshots.last.isEmpty);
    expect(notices, [DeviceWatch.unreachable]);
    expect(snapshots.last, isEmpty);
    stop.complete();
    await running;
    await Future.wait([for (final session in sessions) session.close()]);
  });

  test(
    'periodic refresh discovers Wi-Fi devices without a usbmux event',
    () async {
      final running = watch(
        refreshInterval: const Duration(milliseconds: 10),
      ).run(stop.future);
      await waitUntil(() => snapshots.isNotEmpty);
      connected.add(_wifiPhone);
      await waitUntil(() => snapshots.last.isNotEmpty);
      expect(snapshots.last, ['Wi-Fi Phone']);
      stop.complete();
      await running;
      await Future.wait([for (final session in sessions) session.close()]);
    },
  );

  test('devices --watch --json writes snapshots', () async {
    final output = StringBuffer();
    final command = DevicesCommand(
      list: () async => const [_phone],
      listen: listen,
      write: output.write,
      logVerbose: (_) {},
      untilStopped: () => stop.future,
    );
    final running = (CommandRunner<void>(
      'xcross',
      'test',
    )..addCommand(command)).run(['devices', '--watch', '--json']);
    await waitUntil(() => output.isNotEmpty);
    stop.complete();
    await running;

    final value = jsonDecode(
      const LineSplitter().convert(output.toString()).single,
    );
    expect(value, {
      'v': 1,
      'type': 'devices',
      'devices': [
        {'udid': _phone.udid, 'name': _phone.name, 'connection': 'usb'},
      ],
    });
    await Future.wait([for (final session in sessions) session.close()]);
  });

  test('devices watch sends service diagnostics to verbose logging', () async {
    final output = StringBuffer();
    final verbose = <String>[];
    final command = DevicesCommand(
      list: () async => const [],
      listen: listen,
      write: output.write,
      logVerbose: verbose.add,
      untilStopped: () => stop.future,
    );
    final running = (CommandRunner<void>(
      'xcross',
      'test',
    )..addCommand(command)).run(['devices', '--watch']);
    await waitUntil(() => output.isNotEmpty);
    sessions.single.addError(const UsbmuxUnavailable('closed'));
    await waitUntil(() => verbose.isNotEmpty);
    stop.complete();
    await running;

    expect(output.toString(), 'No connected iPhone was found.\n');
    expect(verbose, [DeviceWatch.unreachable]);
    await Future.wait([for (final session in sessions) session.close()]);
  });

  test('devices --watch --json suppresses verbose outage notices', () async {
    final output = StringBuffer();
    final verbose = <String>[];
    final command = DevicesCommand(
      list: () async => const [],
      listen: listen,
      write: output.write,
      logVerbose: verbose.add,
      untilStopped: () => stop.future,
    );
    final running = (CommandRunner<void>(
      'xcross',
      'test',
    )..addCommand(command)).run(['devices', '--watch', '--json']);
    await waitUntil(() => output.isNotEmpty);
    sessions.single.addError(const UsbmuxUnavailable('closed'));
    await settle();
    stop.complete();
    await running;

    expect(verbose, isEmpty);
    for (final line in const LineSplitter().convert(output.toString())) {
      expect(() => jsonDecode(line), returnsNormally);
    }
    await Future.wait([for (final session in sessions) session.close()]);
  });

  test('stopping immediately before initial relist does not hang', () async {
    stop.complete();
    await watch().run(stop.future).timeout(const Duration(seconds: 2));
    await Future.wait([for (final session in sessions) session.close()]);
  });

  test(
    'immediate attach replacing initial timer does not hang on stop',
    () async {
      final running = watch().run(stop.future);
      sessions.single.add(
        UsbmuxAttached(5, udid: _phone.udid, connectionType: 'USB'),
      );
      stop.complete();
      await running.timeout(const Duration(seconds: 2));
      await Future.wait([for (final session in sessions) session.close()]);
    },
  );

  test(
    'sustained outage reports unreachable only once across retries',
    () async {
      var attempts = 0;
      final running = DeviceWatch(
        listen: () {
          attempts++;
          if (attempts == 1) return listen();
          return Stream<UsbmuxEvent>.error(
            const UsbmuxUnavailable('still down'),
          );
        },
        list: () async => List.of(connected),
        onSnapshot: (devices) =>
            snapshots.add([for (final d in devices) d.name]),
        onNotice: notices.add,
        debounce: const Duration(milliseconds: 5),
        retry: const Duration(milliseconds: 10),
      ).run(stop.future);
      await waitUntil(() => snapshots.isNotEmpty);
      sessions.single.addError(const UsbmuxUnavailable('dropped'));
      await waitUntil(() => attempts >= 3);
      stop.complete();
      await running.timeout(const Duration(seconds: 2));

      expect(attempts, greaterThanOrEqualTo(3));
      expect(notices, [DeviceWatch.unreachable]);
      await Future.wait([for (final session in sessions) session.close()]);
    },
  );

  test('detaching one transport keeps device while another remains', () async {
    connected.add(_phone);
    final running = watch().run(stop.future);
    await waitUntil(() => snapshots.isNotEmpty);
    sessions.single.add(
      UsbmuxAttached(5, udid: _phone.udid, connectionType: 'USB'),
    );
    sessions.single.add(
      UsbmuxAttached(6, udid: _phone.udid, connectionType: 'Network'),
    );
    await settle();
    expect(snapshots.last, ['Test Phone']);

    // Detach USB while Network transport is still attached.
    sessions.single.add(const UsbmuxDetached(5));
    await Future<void>.delayed(Duration.zero);
    expect(snapshots.last, ['Test Phone']);

    // Detach Network transport too -> device drops immediately.
    connected.clear();
    sessions.single.add(const UsbmuxDetached(6));
    await waitUntil(() => snapshots.last.isEmpty);
    expect(snapshots.last, isEmpty);

    stop.complete();
    await running.timeout(const Duration(seconds: 2));
    await Future.wait([for (final session in sessions) session.close()]);
  });

  test('stale device IDs are cleared across reconnect sessions', () async {
    connected.add(_phone);
    final running = watch().run(stop.future);
    await waitUntil(() => snapshots.isNotEmpty);
    sessions.first.add(
      UsbmuxAttached(5, udid: _phone.udid, connectionType: 'USB'),
    );
    await settle();
    expect(snapshots.last, ['Test Phone']);

    // Drop session 1 and wait for session 2 to start and list _phone.
    sessions.first.addError(const UsbmuxUnavailable('restart'));
    await waitUntil(() => sessions.length >= 2 && snapshots.last.isNotEmpty);
    expect(sessions.length, greaterThanOrEqualTo(2));
    expect(snapshots.last, ['Test Phone']);

    // A Detached(5) in session 2 without an Attached(5) in session 2 is ignored.
    sessions[1].add(const UsbmuxDetached(5));
    await Future<void>.delayed(Duration.zero);
    expect(snapshots.last, ['Test Phone']);

    stop.complete();
    await running.timeout(const Duration(seconds: 2));
    await Future.wait([for (final session in sessions) session.close()]);
  });
}
