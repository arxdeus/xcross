// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:cli_kit/shared/errors/errors.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/target/iphone/device/diagnostics/device_codes.dart';
import 'package:xcross/src/target/iphone/device/diagnostics/device_log_backend.dart';
import 'package:xcross/src/target/iphone/device/diagnostics/installed_app_info.dart';
import 'package:xcross/src/target/iphone/device/diagnostics/log_filter.dart';
import 'package:xcross/src/target/iphone/device/diagnostics/log_output.dart';
import 'package:xcross/src/target/iphone/device/diagnostics/push_diagnosis.dart';
import 'package:xcross/src/target/iphone/device/diagnostics/syslog_entry.dart';

part 'logs_command.g.dart';

/// Parsed options for `xcross inspect logs`.
@internal
@CliOptions()
final class LogsArgs {
  @CliOption(help: 'Device UDID (when several are connected).')
  late String? udid;

  @CliOption(help: 'Only this app (bundle id); follows relaunches.')
  late String? app;

  @CliOption(help: 'Process name or pid (repeatable).')
  late List<String> process;

  @CliOption(help: 'Case-insensitive regex on the message.')
  late String? grep;

  @CliOption(
    allowed: SyslogEntry.levels,
    defaultsTo: 'debug',
    help: 'Minimum level.',
  )
  late String level;

  @CliOption(
    allowed: ['push', 'crash', 'flutter'],
    help: 'push/crash need --app.',
  )
  late String? preset;

  @CliOption(help: 'Also write the shown lines to this file.')
  late String? save;

  @CliOption(negatable: false, help: 'NDJSON events on stdout.')
  late bool json;

  @CliOption(help: 'Stop after this many seconds.')
  late String? duration;

  @CliOption(
    name: 'show-sensitive',
    negatable: false,
    help: 'Do not mask UDIDs, push tokens and emails.',
  )
  late bool showSensitive;
}

/// `xcross inspect logs`: stream the iPhone's live log over plain USB.
///
/// Read-only toward the device. Runs until the stream ends, `--duration`
/// passes or the user presses Ctrl+C ([interrupts]).
@internal
final class LogsCommand extends ParsedCommand<LogsArgs, void> {
  LogsCommand({
    required DeviceLogBackend backend,
    required HostFileSystemInterface fileSystem,
    required void Function(List<int>) writeBytes,
    required Stream<void> Function() interrupts,
    Duration pushCheckpoint = const Duration(seconds: 30),
  }) : _backend = backend,
       _fileSystem = fileSystem,
       _writeBytes = writeBytes,
       _interrupts = interrupts,
       _pushCheckpoint = pushCheckpoint;

  final DeviceLogBackend _backend;
  final HostFileSystemInterface _fileSystem;
  final void Function(List<int>) _writeBytes;
  final Stream<void> Function() _interrupts;
  final Duration _pushCheckpoint;

  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateLogsArgsParser(parser);

  @override
  LogsArgs parseOptions(ArgResults results) => _$parseLogsArgsResult(results);

  @override
  String get name => 'logs';

  @override
  String get description =>
      "Stream the iPhone's live log (USB, iOS 16 and 17+; no tunnel, no "
      'DeveloperDiskImage). Filters, push/crash/flutter presets, --json.';

  @override
  String get invocation =>
      'xcross inspect logs [--app <bundle-id>] [--preset push|crash|flutter] '
      '[--process <name>] [--grep <regex>] [--level <level>] [--save <file>] '
      '[--json] [--duration <seconds>]';

  @override
  Future<void> run() async {
    final args = options;
    final appId = args.app;
    final preset = switch (args.preset) {
      'push' => LogPreset.push,
      'crash' => LogPreset.crash,
      'flutter' => LogPreset.flutter,
      _ => LogPreset.none,
    };
    if ((preset == LogPreset.push || preset == LogPreset.crash) &&
        appId == null) {
      usageException('--preset ${preset.name} needs --app <bundle-id>.');
    }
    final durationText = args.duration;
    final seconds = durationText == null ? null : int.tryParse(durationText);
    if (durationText != null && (seconds == null || seconds <= 0)) {
      usageException('--duration takes a positive number of seconds.');
    }
    final grepText = args.grep;
    final RegExp? grep;
    try {
      grep = grepText == null ? null : RegExp(grepText, caseSensitive: false);
    } on FormatException catch (error) {
      usageException('--grep is not a valid regex: ${error.message}');
    }

    try {
      await _stream(
        udid: await _backend.ensureDevice(args.udid),
        appId: appId,
        preset: preset,
        processes: args.process,
        grep: grep,
        minLevel: args.level,
        savePath: args.save,
        json: args.json,
        mask: !args.showSensitive,
        duration: seconds == null ? null : Duration(seconds: seconds),
      );
    } on DeviceFailure catch (failure) {
      throw failure.toCliError();
    }
  }

  Future<void> _stream({
    required String udid,
    required String? appId,
    required LogPreset preset,
    required List<String> processes,
    required RegExp? grep,
    required String minLevel,
    required String? savePath,
    required bool json,
    required bool mask,
    required Duration? duration,
  }) async {
    InstalledAppInfo? app;
    if (appId != null) {
      final entry = (await _backend.installedApps(udid))[appId];
      if (entry == null) {
        throw DeviceFailure(
          DeviceCodes.appNotInstalled,
          '$appId is not installed on the iPhone.',
        );
      }
      app = InstalledAppInfo.fromAppsList(appId, entry);
    }
    final executable = app == null ? null : (app.executable ?? appId);
    final filter = LogFilter(
      appExecutable: executable,
      bundleId: appId,
      processes: processes,
      grep: grep,
      minLevel: minLevel,
      preset: preset,
    );
    final diagnosis = preset == LogPreset.push && app != null
        ? PushDiagnosis(
            bundleId: app.bundleId,
            entitlement: app.push,
            appExecutable: executable,
          )
        : null;

    RandomAccessFile? save;
    if (savePath != null) {
      try {
        final saveFile = _fileSystem.file(savePath);
        saveFile.parent.createSync(recursive: true);
        save = saveFile.openSync(mode: FileMode.write);
      } on FileSystemException catch (error) {
        throw CliError(
          'Could not open --save path "$savePath": ${error.message}',
        );
      }
    }

    try {
      void emit(String text) {
        final bytes = utf8.encode(text);
        _writeBytes(bytes);
        save?.writeFromSync(bytes);
      }

      void notice(String message) => emit(
        json
            ? ndjsonLine({'v': 1, 'type': 'notice', 'message': message})
            : '$message\n',
      );

      void report(PushDiagnosis value) =>
          emit(json ? ndjsonLine(value.toJson()) : value.toHuman());

      if (executable != null) {
        notice('Waiting for $executable logs — launch the app on the iPhone.');
      }

      final session = await _backend.syslog(udid);
      final done = Completer<void>();
      void finish() {
        if (!done.isCompleted) done.complete();
      }

      var lines = 0;
      var appSeen = false;
      Object? streamError;
      Timer? checkpoint;
      void scheduleCheckpoint() {
        checkpoint?.cancel();
        checkpoint = Timer(_pushCheckpoint, () {
          if (diagnosis != null) report(diagnosis);
        });
      }

      if (diagnosis != null) scheduleCheckpoint();

      final subscription = session.lines.listen(
        (line) {
          final entry = SyslogEntry.tryParse(line);
          if (entry == null) return;
          lines++;
          final fromApp = executable != null && entry.process == executable;
          if (fromApp && !appSeen) {
            appSeen = true;
            diagnosis?.sawApp();
            if (diagnosis != null) scheduleCheckpoint();
          }
          final event = filter.apply(entry, mask: mask);
          if (event == null) return;
          diagnosis?.observe(event, fromApp: fromApp);
          emit(json ? ndjsonLine(event.toJson()) : '${event.toHumanLine()}\n');
        },
        onDone: finish,
        onError: (Object error) {
          streamError = error;
          finish();
        },
      );
      final interrupt = _interrupts().listen((_) => finish());
      final timer = duration == null ? null : Timer(duration, finish);

      try {
        await done.future;
      } finally {
        timer?.cancel();
        checkpoint?.cancel();
        await interrupt.cancel();
        await subscription.cancel();
        await session.stop();
      }

      if (streamError != null || (lines == 0 && session.errors.isNotEmpty)) {
        final parts = [
          ...session.errors,
          if (streamError != null) '$streamError',
        ];
        final detail = parts.join('\n');
        if (PymdDeviceLogBackend.isTrustError(detail)) {
          throw DeviceFailure(
            DeviceCodes.notTrusted,
            'The iPhone is locked or does not trust this computer.',
          );
        }
        throw DeviceFailure(
          DeviceCodes.syslogFailed,
          'The device log stream stopped: ${parts.last}',
        );
      }
      if (diagnosis != null) report(diagnosis);
      if (executable != null && !appSeen && !json) {
        emit(
          'No lines from $executable. If the app ran, it may log nothing in '
          'release builds; try a profile or debug build.\n',
        );
      }
    } finally {
      save?.closeSync();
    }
  }
}
