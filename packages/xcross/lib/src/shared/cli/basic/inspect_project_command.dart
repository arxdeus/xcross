// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/flutter/project/project_inspection.dart';
import 'package:xcross/src/shared/inspect/report_json.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_inspection.dart';
import 'package:yaml/yaml.dart';

part 'inspect_project_command.g.dart';

@internal
@CliOptions()
final class InspectProjectArgs {
  @CliOption(negatable: false, help: 'Print one JSON object instead of text.')
  late bool json;
}

/// `xcross inspect project`: read the iOS project settings and report issues.
///
/// Read-only report: exits 0 once the report is written, even when `errors > 0`
/// (matching `xcross inspect <ipa|app>`). Callers automating checks should
/// inspect the `errors` count in `--json` output.
@internal
final class InspectProjectCommand
    extends ParsedCommand<InspectProjectArgs, void> {
  InspectProjectCommand({
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    required PbxProjectReader pbxReader,
    required String Function() projectRoot,
    required void Function(String) write,
    void Function(String)? logVerbose,
  }) : _fileSystem = fileSystem,
       _paths = paths,
       _pbxReader = pbxReader,
       _projectRoot = projectRoot,
       _write = write,
       _logVerbose = logVerbose;

  final HostFileSystemInterface _fileSystem;
  final p.Context _paths;
  final PbxProjectReader _pbxReader;
  final String Function() _projectRoot;
  final void Function(String) _write;
  final void Function(String)? _logVerbose;

  @override
  String get name => 'project';

  @override
  String get description =>
      'Check the iOS project settings, push, Firebase, and app version.';

  @override
  String get invocation => 'xcross inspect project [--json]';

  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateInspectProjectArgsParser(parser);

  @override
  InspectProjectArgs parseOptions(ArgResults results) =>
      _$parseInspectProjectArgsResult(results);

  @override
  Future<void> run() async {
    if (argResults!.rest.isNotEmpty) {
      usageException('Unexpected arguments: ${argResults!.rest.join(' ')}.');
    }
    final args = options;
    final root = _projectRoot();
    final hasPubspec = _fileSystem
        .file(_paths.join(root, 'pubspec.yaml'))
        .existsSync();
    // Suppress trace logging in --json mode because logTrace writes to stdout
    // and would corrupt the single JSON document.
    final traceLog = args.json ? null : _logVerbose;
    final report =
        !hasPubspec &&
            SwiftProjectInspector.hasSwiftProject(_fileSystem, _paths, root)
        ? SwiftProjectInspector(
            fileSystem: _fileSystem,
            paths: _paths,
            projectRoot: root,
            pbxReader: _pbxReader,
            logVerbose: traceLog,
          ).inspect()
        : ProjectInspector(
            fileSystem: _fileSystem,
            paths: _paths,
            projectRoot: root,
            pbxReader: _pbxReader,
            logVerbose: traceLog,
          ).inspect();

    final dartNative = hasPubspec && _isDartNative(root);
    if (args.json) {
      _write(
        encodeReportJson({
          ...report.toJson(),
          if (dartNative) 'framework': 'dartnative',
        }),
      );
      return;
    }
    if (dartNative) _write('Framework: dartnative\n');
    _write(formatTextReport(report));
  }

  bool _isDartNative(String root) {
    try {
      final pubspec = _fileSystem.file(_paths.join(root, 'pubspec.yaml'));
      final Object? doc = loadYaml(pubspec.readAsStringSync());
      final dependencies = doc is YamlMap ? doc['dependencies'] : null;
      return dependencies is YamlMap && dependencies.containsKey('dartnative');
    } on Object {
      // ProjectInspector already handles unreadable or malformed pubspecs.
      return false;
    }
  }

  /// Renders [report] as human-readable text with secrets redacted.
  static String formatTextReport(ProjectInspection report) {
    final out = StringBuffer();
    for (final group in report.groups) {
      out.writeln(group.title);
      for (final item in group.items) {
        final mark = _statusMark(item.status);
        final value = item.displayValue ?? '(none)';
        out.writeln('  $mark ${item.label.padRight(24)} $value');
        if (item.message case final message?) {
          out.writeln('       $message');
        }
      }
    }
    out.writeln(_summaryLine(report));
    return out.toString();
  }

  static String _statusMark(InspectStatus status) => switch (status) {
    InspectStatus.ok => 'ok  ',
    InspectStatus.info => '    ',
    InspectStatus.warning => 'warn',
    InspectStatus.error => 'FAIL',
  };

  static String _summaryLine(ProjectInspection report) {
    final errors = report.count(InspectStatus.error);
    final warnings = report.count(InspectStatus.warning);
    if (errors == 0 && warnings == 0) return 'Ready.';
    final problemWord = errors == 1 ? 'problem' : 'problems';
    final warningWord = warnings == 1 ? 'warning' : 'warnings';
    return '$errors $problemWord, $warnings $warningWord.';
  }
}
