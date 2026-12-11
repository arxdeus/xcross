// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:args/command_runner.dart';
import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:cli_kit/shared/errors/errors.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/inspect/human_summary.dart';
import 'package:xcross/src/shared/inspect/inspect_failure.dart';
import 'package:xcross/src/shared/inspect/inspect_source.dart';
import 'package:xcross/src/shared/inspect/inspector.dart';
import 'package:xcross/src/shared/inspect/report_json.dart';
import 'package:xcross/src/shared/inspect/report_normalizer.dart';

part 'inspect_command.g.dart';

@internal
@CliOptions()
final class InspectArgs {
  @CliOption(negatable: false, help: 'Print one JSON document (schema v1).')
  late bool json;

  @CliOption(
    negatable: false,
    help: 'Normalize volatile fields in JSON output.',
  )
  late bool normalize;
}

@internal
final class InspectCommand extends ParsedCommand<InspectArgs, void> {
  InspectCommand({
    required HostFileSystemInterface fileSystem,
    required void Function(String) write,
    Iterable<Command<void>> subcommands = const [],
  }) : _fileSystem = fileSystem,
       _write = write {
    for (final command in subcommands) {
      addSubcommand(command);
    }
  }

  final HostFileSystemInterface _fileSystem;
  final void Function(String) _write;

  @override
  String get name => 'inspect';

  @override
  String get description =>
      'Inspect an .ipa or .app bundle, or run project, devices, logs, or '
      'crash checks.';

  @override
  String get invocation =>
      'xcross inspect <ipa|app> [--json] [--normalize] | '
      '<project|devices|logs|crash>';

  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateInspectArgsParser(parser);

  @override
  InspectArgs parseOptions(ArgResults results) =>
      _$parseInspectArgsResult(results);

  @override
  Future<void> run() async {
    final positional = argResults!.rest;
    if (positional.length != 1) {
      usageException('Pass exactly one .ipa file or .app directory.');
    }
    if (options.normalize && !options.json) {
      usageException('--normalize requires --json.');
    }
    InspectSource? source;
    try {
      source = InspectSource.open(_fileSystem, positional.single);
      final report = inspectBundle(source);
      if (options.json) {
        final document = report.toJson();
        _write(
          encodeReportJson(
            options.normalize ? normalizeReportJson(document) : document,
          ),
        );
      } else {
        _write(renderHumanSummary(report));
      }
    } on InspectFailure catch (failure) {
      if (options.json) _write(encodeReportJson(failure.toJson()));
      throw CliError(
        '[${failure.code}] ${failure.message}\nhint: ${failure.hint}',
      );
    } finally {
      source?.close();
    }
  }
}
