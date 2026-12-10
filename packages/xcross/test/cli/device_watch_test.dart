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

  test(
    'takes an initial snapshot and updates after attach and detach',
    () async {
      final running = watch().run(stop.future);
      await settle();
      expect(snapshots, [<String>[]]);

      connected.add(_phone);
      sessions.single.add(
        UsbmuxAttached(5, udid: _phone.udid, connectionType: 'USB'),
      );
      await settle();
      expect(snapshots.last, ['Test Phone']);

      sessions.single.add(const UsbmuxDetached(5));
      await Future<void>.delayed(Duration.zero);
      expect(snapshots.last, isEmpty);
      stop.complete();
      await running;
      await Future.wait([for (final session in sessions) session.close()]);
    },
  );

  test('reports a service outage once and reconnects', () async {
    final running = watch().run(stop.future);
    await settle();
    sessions.single.addError(const UsbmuxUnavailable('closed'));
    await settle();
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
      await settle();
      connected.add(_wifiPhone);
      await settle();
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
    await settle();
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
    await settle();
    sessions.single.addError(const UsbmuxUnavailable('closed'));
    await settle();
    stop.complete();
    await running;

    expect(output.toString(), 'No connected iPhone was found.\n');
    expect(verbose, [DeviceWatch.unreachable]);
    await Future.wait([for (final session in sessions) session.close()]);
  });
}
