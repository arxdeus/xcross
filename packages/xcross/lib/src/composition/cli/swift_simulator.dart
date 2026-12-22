// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';

import 'package:args/args.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/errors/errors.dart';

typedef Simctl = Future<String> Function(List<String> arguments);

Simctl simulatorTool(
  ProcessRunner<PlatformHostInterface> runner,
) => (args) async {
  if (runner.host is! MacOSHostInterface) {
    throw XcrossError('Simulator deployment requires macOS and Xcode simctl.');
  }
  // Bypass the cross-toolchain xcrun shim on PATH.
  final result = await runner.run('/usr/bin/xcrun', ['simctl', ...args]);
  if (result.exitCode != 0) {
    throw XcrossError('simctl ${args.first} failed: ${result.stderr.trim()}');
  }
  return result.stdout;
};

Future<String> checkSimulator(
  ArgResults args,
  Simctl simctl,
  Never Function(String) usageException,
) async {
  for (final flag in [
    'device-id',
    'usb',
    'wifi',
    'device-connection',
    'watch',
  ]) {
    if (args.options.contains(flag) && args.wasParsed(flag)) {
      usageException(
        '--$flag cannot be used with --target-platform simulator.',
      );
    }
  }
  final udid = args.option('udid') ?? '';
  if (!RegExp(
    r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
    caseSensitive: false,
  ).hasMatch(udid)) {
    usageException('Specify --udid with the UUID of a booted iOS simulator.');
  }
  final listing = await simctl(['list', '--json', 'devices']);
  final data = jsonDecode(listing) as Map<String, dynamic>;
  final devices = data['devices'] as Map<String, dynamic>;
  for (final entry in devices.entries) {
    if (!entry.key.contains('.SimRuntime.iOS-')) continue;
    for (final device in entry.value as List<Object?>) {
      if (device case {
        'state': 'Booted',
        'udid': final String id,
      } when id.toLowerCase() == udid.toLowerCase()) {
        return id;
      }
    }
  }
  throw XcrossError('No booted iOS simulator with UUID $udid.');
}
