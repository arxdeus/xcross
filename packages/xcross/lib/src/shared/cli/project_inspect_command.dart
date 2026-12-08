// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/flutter/project/project_inspection.dart';

/// Namespace for project inspection commands.
@internal
final class ProjectCommand extends Command<void> {
  ProjectCommand({
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    required String Function() projectRoot,
    required void Function(String) write,
  }) {
    addSubcommand(
      ProjectInspectCommand(
        fileSystem: fileSystem,
        paths: paths,
        projectRoot: projectRoot,
        write: write,
      ),
    );
  }

  @override
  String get name => 'project';

  @override
  String get description => 'Inspect or change settings saved with a project.';
}

/// `xcross project inspect`: read the iOS project settings and report issues.
@internal
final class ProjectInspectCommand extends Command<void> {
  ProjectInspectCommand({
    required this.fileSystem,
    required this.paths,
    required this.projectRoot,
    required this.write,
  }) {
    argParser.addFlag(
      'json',
      negatable: false,
      help: 'Print one JSON object instead of text.',
    );
  }

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final String Function() projectRoot;
  final void Function(String) write;

  @override
  String get name => 'inspect';

  @override
  String get description =>
      'Check the iOS project settings, push, Firebase, and app version.';

  @override
  Future<void> run() async {
    final root = projectRoot();
    final report = ProjectInspector(
      fileSystem: fileSystem,
      paths: paths,
      projectRoot: root,
    ).inspect();
    if (argResults!.flag('json')) {
      write('${jsonEncode(report.toJson())}\n');
      return;
    }
    for (final group in report.groups) {
      write('${group.title}\n');
      for (final item in group.items) {
        final mark = switch (item.status) {
          InspectStatus.ok => 'ok  ',
          InspectStatus.info => '    ',
          InspectStatus.warning => 'warn',
          InspectStatus.error => 'FAIL',
        };
        final value = item.value == null
            ? '(none)'
            : item.secret && item.value!.length > 8
            ? '${item.value!.substring(0, 4)}…'
                  '${item.value!.substring(item.value!.length - 3)}'
            : item.value!;
        write('  $mark ${item.label.padRight(24)} $value\n');
        if (item.message case final message?) write('       $message\n');
      }
    }
    final errors = report.count(InspectStatus.error);
    final warnings = report.count(InspectStatus.warning);
    write(
      errors == 0 && warnings == 0
          ? 'Ready.\n'
          : '$errors problem${errors == 1 ? '' : 's'}, '
                '$warnings warning${warnings == 1 ? '' : 's'}.\n',
    );
  }
}
