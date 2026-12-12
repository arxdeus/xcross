// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:dart_mobile_device/shared/errors/errors.dart';
import 'package:dart_mobile_device/src/shared/device/models/tunnel.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:meta/meta.dart';

@internal
final class DeveloperDiskImage {
  const DeveloperDiskImage(this.pymd, {required this.describeFailure});
  final Pymd pymd;
  final String Function(List<String>) describeFailure;

  Future<void> mountOverRsd(Tunnel tunnel) => pymd.runner.log.logStep(
    'Mounting Developer Disk Image',
    () => pymd.run([
      'mounter',
      'auto-mount',
      '--rsd',
      tunnel.address,
      '${tunnel.port}',
    ], timeout: const Duration(seconds: 30)),
  );

  Future<void> mountUsb() async {
    final argv = await pymd.elevatedArgs(['mounter', 'auto-mount']);
    pymd.runner.log.logTrace(
      '[pymobiledevice3] mounting DDI: ${argv.join(' ')}',
    );
    await pymd.runner.log.logStep('Mounting Developer Disk Image', () async {
      final result = await pymd.runner.run(
        argv.first,
        argv.sublist(1),
        environment: pymd.usbmuxEnvironment(),
      );
      pymd.runner.log.logTrace(result.stdout.trim());
      final stderr = result.stderr.trim();
      // auto-mount can report a disconnect (even with exit 0) when the
      // phone is connected but Developer Mode is off.
      final disconnected = stderr.contains('Device is not connected');
      if (disconnected && await _developerModeDisabled()) {
        throw TunnelError(
          'Developer Mode is disabled. On the iPhone, enable it in '
          'Settings > Privacy & Security > Developer Mode. '
          'Restart the iPhone, confirm the prompt, then retry xcross tunnel.',
        );
      }
      if (result.exitCode != 0 ||
          disconnected ||
          stderr.contains('Failed to connect to usbmuxd socket')) {
        throw TunnelError(
          'mounter auto-mount failed (exit ${result.exitCode}).\n'
          '${describeFailure(stderr.isEmpty ? const [] : stderr.split('\n'))}'
          'Retry manually:\n'
          '    ${pymd.elevatedCommand('mounter auto-mount')}',
        );
      }
    });
  }

  Future<bool> _developerModeDisabled() async {
    try {
      final status = await pymd.run([
        'amfi',
        'developer-mode-status',
      ], timeout: const Duration(seconds: 5));
      return status.stdout.trim() == 'false';
    } on Exception {
      // A disconnected device or unsupported command must not hide the
      // original mount failure.
      return false;
    }
  }
}
