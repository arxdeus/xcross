// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/errors/errors.dart';
import 'package:meta/meta.dart';

/// A stable device-command code with its fix hint
/// used by the device log and crash report commands.
@internal
final class DeviceCode {
  const DeviceCode(this.code, this.hint);

  final String code;
  final String hint;
}

/// Codes used by `xcross inspect logs`, `xcross inspect logs --preset push`,
/// and `xcross inspect crash`.
@internal
abstract final class DeviceCodes {
  static const notFound = DeviceCode(
    'device.not_found',
    'Connect the iPhone with a cable, unlock it and tap Trust, then retry '
        '(or pass --udid when more than one iPhone is connected).',
  );
  static const selectRequired = DeviceCode(
    'device.select_required',
    'Pass --udid <id> to pick one (list them with: xcross inspect devices).',
  );
  static const notTrusted = DeviceCode(
    'device.not_trusted',
    'Unlock the iPhone and tap Trust on "Trust This Computer?", then retry.',
  );
  static const syslogFailed = DeviceCode(
    'device.syslog_failed',
    'Check that the iPhone is connected over USB and unlocked, then retry.',
  );
  static const appNotInstalled = DeviceCode(
    'app.not_installed',
    'Check the bundle id (provide a bundle id with `--app`), or '
        'install the app first.',
  );
  static const crashNotFound = DeviceCode(
    'crash.not_found',
    'Run `xcross inspect crash list` to see the available reports.',
  );
}

/// A coded failure of a device command.
@internal
final class DeviceFailure implements Exception {
  DeviceFailure(DeviceCode code, this.message, {String? hint})
    : code = code.code,
      hint = hint ?? code.hint;

  final String code;
  final String message;
  final String hint;

  /// `error: [code] message` + `hint:` through the CLI runner.
  CliError toCliError() => CliError('[$code] $message\nhint: $hint');

  @override
  String toString() => '[$code] $message';
}
