// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:dart_mobile_device/host/shared/usbmux_listen.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/target/iphone/cli/basic/device_watch.dart';

part 'devices_command.g.dart';

@internal
@CliOptions()
final class DevicesArgs {
  @CliOption(negatable: false, help: 'Write newline-delimited JSON.')
  late bool json;

  @CliOption(
    negatable: false,
    help: 'Keep running and report devices when they connect or disconnect.',
  )
  late bool watch;
}

@internal
final class DevicesCommand extends ParsedCommand<DevicesArgs, void> {
  DevicesCommand({
    required Future<List<Device>> Function() list,
    required Stream<UsbmuxEvent> Function() listen,
    required void Function(String text) write,
    required void Function(String message) logVerbose,
    Future<void> Function()? untilStopped,
  }) : _list = list,
       _listen = listen,
       _write = write,
       _logVerbose = logVerbose,
       _untilStopped =
           untilStopped ?? (() => ProcessSignal.sigint.watch().first);

  final Future<List<Device>> Function() _list;
  final Stream<UsbmuxEvent> Function() _listen;
  final void Function(String text) _write;
  final void Function(String message) _logVerbose;
  final Future<void> Function() _untilStopped;

  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateDevicesArgsParser(parser);

  @override
  DevicesArgs parseOptions(ArgResults results) =>
      _$parseDevicesArgsResult(results);

  @override
  String get name => 'devices';

  @override
  String get description => 'List connected iPhones and watch for changes.';

  @override
  Future<void> run() async {
    final args = options;
    if (args.watch) {
      final json = args.json;
      await _watch(json: json);
      return;
    }
    _snapshot(await _list(), json: args.json);
  }

  Future<void> _watch({required bool json}) async {
    List<Device>? previous;
    await DeviceWatch(
      listen: _listen,
      list: _list,
      onSnapshot: (devices) {
        if (json) {
          _write(
            '${jsonEncode({
              'v': 1,
              'type': 'devices',
              'devices': [for (final device in devices) _deviceJson(device)],
            })}\n',
          );
        } else {
          _write(_changes(previous, devices));
        }
        previous = devices;
      },
      onNotice: (message) {
        _logVerbose(message);
      },
    ).run(_untilStopped());
  }

  void _snapshot(List<Device> devices, {required bool json}) {
    if (json) {
      for (final device in devices) {
        _write('${jsonEncode(_deviceJson(device))}\n');
      }
    } else if (devices.isEmpty) {
      _write('No connected iPhone was found.\n');
    } else {
      for (final device in devices) {
        _write('${device.name}  ${device.udid}\n');
      }
    }
  }

  static Map<String, Object> _deviceJson(Device device) => {
    'udid': device.udid,
    'name': device.name,
    'connection': device.type.name,
  };

  static String _changes(List<Device>? before, List<Device> now) {
    if (before == null) {
      if (now.isEmpty) return 'No connected iPhone was found.\n';
      return now.map((device) => '${device.name}  ${device.udid}\n').join();
    }
    final had = {for (final device in before) device.udid};
    final has = {for (final device in now) device.udid};
    final out = StringBuffer();
    for (final device in before) {
      if (!has.contains(device.udid)) out.writeln('- ${device.name}');
    }
    for (final device in now) {
      if (!had.contains(device.udid)) out.writeln('+ ${device.name}');
    }
    return out.toString();
  }
}
