// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';

/// Groups device OS version detection.
final class OsVersion {
  OsVersion(this.pymd);
  final Pymd pymd;

  /// Full `ProductVersion` for [udid] (for example `16.7.10`), via
  /// `lockdown info` then `ideviceinfo`. Returns null if neither tool can
  /// provide it.
  ///
  /// [overTunnel] reads through tunneld's RSD tunnel (`--tunnel`) instead of
  /// usbmuxd (`--udid`) — required for wireless devices on Linux/Windows,
  /// where usbmuxd cannot reach them at all.
  Future<String?> deviceOSVersion(
    String udid, {
    bool overTunnel = false,
  }) async =>
      await _versionFromPymdLockdown(udid, overTunnel: overTunnel) ??
      (overTunnel ? null : await _versionFromIdeviceinfo(udid));

  /// Major OS version for [udid], via `lockdown info` then `ideviceinfo`.
  /// Returns null if neither tool can provide [ProductVersion].
  ///
  /// [overTunnel] reads through tunneld's RSD tunnel (`--tunnel`) instead of
  /// usbmuxd (`--udid`) — required for wireless devices on Linux/Windows,
  /// where usbmuxd cannot reach them at all.
  Future<int?> deviceOSMajorVersion(
    String udid, {
    bool overTunnel = false,
  }) async {
    final version = await deviceOSVersion(udid, overTunnel: overTunnel);
    return version == null ? null : parseMajorVersion(version);
  }

  /// Parses the leading major version number from a `ProductVersion` string.
  static int? parseMajorVersion(String version) {
    final trimmed = version.trim();
    if (trimmed.isEmpty) return null;
    return int.tryParse(trimmed.split('.').first);
  }

  Future<String?> _versionFromPymdLockdown(
    String udid, {
    required bool overTunnel,
  }) async {
    try {
      // Bounded: over a wireless tunnel a napping phone can stretch this
      // read arbitrarily, and the version gate must not hang the run — a
      // null answer already degrades gracefully at the caller.
      final result = await pymd.run([
        'lockdown',
        'info',
        if (overTunnel) ...['--tunnel', udid] else ...['--udid', udid],
      ], timeout: const Duration(seconds: 30));
      final stdout = result.stdout.trim();
      if (stdout.isEmpty) {
        pymd.runner.log.logWarn(
          'pymobiledevice3 lockdown info returned empty stdout '
          '(exit ${result.exitCode}); trying ideviceinfo…',
        );
        return null;
      }
      final Object? info = jsonDecode(stdout);
      if (info case {'ProductVersion': final String version}) {
        final trimmed = version.trim();
        return trimmed.isEmpty ? null : trimmed;
      }
      return null;
    } on Object catch (e) {
      pymd.runner.log.logWarn(
        'Could not determine device OS version via pymobiledevice3: $e',
      );
      return null;
    }
  }

  Future<String?> _versionFromIdeviceinfo(String udid) async {
    try {
      final result = await pymd.runner.run(
        await pymd.runner.locateTool('ideviceinfo'),
        ['-u', udid, '-k', 'ProductVersion'],
      );
      if (result.exitCode != 0) {
        final msg = result.stderr.trim().isNotEmpty
            ? result.stderr.trim()
            : result.stdout;
        pymd.runner.log.logWarn('ideviceinfo ProductVersion failed: $msg');
        return null;
      }
      final trimmed = result.stdout.trim();
      return trimmed.isEmpty ? null : trimmed;
    } on Object catch (e) {
      pymd.runner.log.logWarn(
        'Could not determine device OS version via ideviceinfo: $e',
      );
      return null;
    }
  }
}
