// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:args/command_runner.dart';
import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/target/iphone/device/diagnostics/crash_tools.dart';
import 'package:xcross/src/target/iphone/device/diagnostics/device_codes.dart';
import 'package:xcross/src/target/iphone/device/diagnostics/device_log_backend.dart';
import 'package:xcross/src/target/iphone/device/diagnostics/log_output.dart';

part 'crashes_command.g.dart';

/// `xcross inspect crash list|pull`.
@internal
final class CrashesCommand extends Command<void> {
  CrashesCommand({
    required DeviceLogBackend backend,
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    required String cacheRoot,
    required void Function(List<int>) writeBytes,
  }) {
    final shared = CrashTools(
      backend: backend,
      fileSystem: fileSystem,
      paths: paths,
      cacheRoot: cacheRoot,
      writeBytes: writeBytes,
    );
    addSubcommand(CrashesListCommand(shared));
    addSubcommand(CrashesPullCommand(shared));
  }

  @override
  String get name => 'crash';

  @override
  String get description => 'List and pull crash reports from the iPhone.';
}

/// `xcross inspect crash list [--app <bundle-id>] [--json]`.
@internal
@CliOptions()
final class CrashesListArgs {
  @CliOption(help: 'Device UDID (when several are connected).')
  late String? udid;

  @CliOption(help: "Only this app's crashes (bundle id).")
  late String? app;

  @CliOption(negatable: false, help: 'NDJSON crash events.')
  late bool json;
}

@internal
final class CrashesListCommand extends ParsedCommand<CrashesListArgs, void> {
  CrashesListCommand(this._tools);

  final CrashTools _tools;
  static const _detailLimit = 20;

  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateCrashesListArgsParser(parser);

  @override
  CrashesListArgs parseOptions(ArgResults results) =>
      _$parseCrashesListArgsResult(results);

  @override
  String get name => 'list';

  @override
  String get description => 'Crash reports on the device, newest first.';

  @override
  Future<void> run() async {
    final args = options;
    try {
      final udid = await _tools.backend.ensureDevice(args.udid);
      final reports = await _tools.reports(udid, args.app);
      final detailed = reports.take(_detailLimit).toList();
      final summaries = detailed.isEmpty
          ? const <String, PulledCrash>{}
          : await _tools.pullAndRead(
              udid,
              detailed,
              _tools.paths.join(
                _tools.cacheRoot,
                'xcross-crash-cache',
                _cacheSegment(udid),
              ),
            );
      if (reports.isEmpty && !args.json) {
        _tools.write('No crash reports.\n');
      }
      for (final report in reports) {
        final type = summaries[report.name]?.summary.exceptionType;
        _tools.write(
          args.json
              ? ndjsonLine({
                  'v': 1,
                  'type': 'crash',
                  'name': report.name,
                  'process': report.process,
                  'time': report.time,
                  'exceptionType': type,
                })
              : '${report.time.replaceFirst('T', ' ')}  ${report.process}  '
                    '${type ?? '-'}  ${report.name}\n',
        );
      }
    } on DeviceFailure catch (failure) {
      throw failure.toCliError();
    }
  }

  static String _cacheSegment(String udid) =>
      udid.replaceAll(RegExp('[^A-Za-z0-9_-]'), '_');
}

/// `xcross inspect crash pull (<name> | --latest) [--app] [--out <dir>]`.
@internal
@CliOptions()
final class CrashesPullArgs {
  @CliOption(help: 'Device UDID (when several are connected).')
  late String? udid;

  @CliOption(help: 'Limit --latest to this app (bundle id).')
  late String? app;

  @CliOption(negatable: false, help: 'The newest report.')
  late bool latest;

  @CliOption(defaultsTo: 'crash-reports', help: 'Directory.')
  late String out;
}

@internal
final class CrashesPullCommand extends ParsedCommand<CrashesPullArgs, void> {
  CrashesPullCommand(this._tools);

  final CrashTools _tools;

  static const _shareNote =
      'Note: the saved report can contain device identifiers; mask them '
      'before sharing it publicly.';

  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateCrashesPullArgsParser(parser);

  @override
  CrashesPullArgs parseOptions(ArgResults results) =>
      _$parseCrashesPullArgsResult(results);

  @override
  String get name => 'pull';

  @override
  String get description =>
      'Save a crash report and print its exception summary.';

  @override
  String get invocation =>
      'xcross inspect crash pull (<name> | --latest) [--app <bundle-id>] '
      '[--out <dir>]';

  @override
  Future<void> run() async {
    final args = options;
    final positional = argResults!.rest;
    final latest = args.latest;
    if (latest == positional.isNotEmpty || positional.length > 1) {
      usageException('Pass one report name, or --latest.');
    }
    try {
      final udid = await _tools.backend.ensureDevice(args.udid);
      final reports = await _tools.reports(udid, args.app);
      final wanted = latest
          ? null
          : positional.single.split(RegExp(r'[/\\]')).last;
      final report = latest
          ? (reports.isEmpty ? null : reports.first)
          : reports.where((r) => r.name == wanted).firstOrNull;
      if (report == null) {
        throw DeviceFailure(
          DeviceCodes.crashNotFound,
          latest ? 'No crash report found.' : '$wanted is not on the device.',
        );
      }
      final pulled = (await _tools.pullAndRead(udid, [
        report,
      ], args.out))[report.name];
      if (pulled == null) {
        throw DeviceFailure(
          DeviceCodes.crashNotFound,
          '${report.name} could not be copied from the iPhone.',
        );
      }
      final summary = pulled.summary;
      final exceptionLine =
          'exception: ${summary.exceptionType ?? 'unknown'}'
          '${summary.signal == null ? '' : ' (${summary.signal})'}';
      final lines = <String>[
        'Saved ${pulled.shownPath}',
        '${report.process} crashed at ${report.time.replaceFirst('T', ' ')}',
        exceptionLine,
        if (summary.frames.isNotEmpty) ...[
          'crashed thread:',
          for (final frame in summary.frames) '  $frame',
        ],
        _shareNote,
      ];
      _tools.write('${lines.join('\n')}\n');
    } on DeviceFailure catch (failure) {
      throw failure.toCliError();
    }
  }
}
