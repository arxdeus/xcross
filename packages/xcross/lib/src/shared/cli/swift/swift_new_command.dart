// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:build_cli_annotations/build_cli_annotations.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/cli/internal/parsed_command.dart';
import 'package:xcross/src/shared/swift_app/scaffold/swift_project_scaffolder.dart';

part 'swift_new_command.g.dart';

/// Options for `xcross swift new <name>`.
@internal
@CliOptions()
final class SwiftNewArgs {
  @CliOption(
    defaultsTo: 'com.example',
    help:
        'Reverse-DNS organization identifier used to derive the bundle ID '
        'when --bundle-id is omitted.',
  )
  late String orgId;

  @CliOption(
    help:
        'Explicit CFBundleIdentifier (stored as swift.bundle_id in '
        'xcross_project.yaml instead of swift.org_id).',
  )
  late String? bundleId;

  @CliOption(
    negatable: false,
    help:
        'Generate an executable Package.swift product instead of a library '
        'product.',
  )
  late bool executable;

  @CliOption(
    negatable: false,
    help:
        'Skip generating .sourcekit-lsp/config.json and set swift.skip_lsp: '
        'true in xcross_project.yaml.',
  )
  late bool skipLsp;

  @CliOption(
    negatable: false,
    help: 'Overwrite existing files in a non-empty target directory.',
  )
  late bool force;

  @CliOption(
    valueHelp: 'path',
    help:
        'Parent directory where <name> is created (defaults to the current '
        'directory).',
  )
  late String? directory;
}

/// `xcross swift new <name>` — scaffold a new SwiftUI iOS SwiftPM project.
@internal
final class SwiftNewCommand extends ParsedCommand<SwiftNewArgs, void> {
  SwiftNewCommand({required this.host, required this.log, String? directory})
    : _defaultDirectory = directory;

  final PlatformHostInterface host;
  final Log log;
  final String? _defaultDirectory;

  @override
  ArgParser populateOptions(ArgParser parser) =>
      _$populateSwiftNewArgsParser(parser);

  @override
  SwiftNewArgs parseOptions(ArgResults results) =>
      _$parseSwiftNewArgsResult(results);

  @override
  String get name => 'new';

  @override
  String get description => 'Create a new SwiftUI iOS app project.';

  @override
  String get invocation => 'xcross swift new <name> [arguments]';

  @override
  Future<void> run() async {
    final rest = argResults!.rest;
    if (rest.length != 1) {
      usageException('Pass a single project name: $invocation');
    }
    final projectName = rest.single;
    final paths = host.paths.context;
    final baseDir = _defaultDirectory ?? paths.current;
    final rawParent = options.directory;
    final String parentDir;
    if (rawParent != null) {
      final trimmed = rawParent.trim();
      if (trimmed.isEmpty) {
        usageException('--directory must not be empty.');
      }
      parentDir = paths.isAbsolute(trimmed)
          ? paths.normalize(trimmed)
          : paths.normalize(paths.join(baseDir, trimmed));
    } else {
      parentDir = paths.normalize(baseDir);
    }

    final targetDirectory = paths.join(parentDir, projectName);
    final result = await SwiftProjectScaffolder(host.fileSystem, paths)
        .scaffold(
          SwiftScaffoldOptions(
            name: projectName,
            targetDirectory: targetDirectory,
            orgId: options.orgId,
            bundleId: options.bundleId,
            executableProduct: options.executable,
            skipLsp: options.skipLsp,
            overwrite: options.force,
          ),
        );

    log.logDone(
      'Created ${result.packageName} (${result.bundleId}) at '
      '${result.projectDirectory}',
    );
    for (final created in result.createdFiles) {
      log.logStatus('  $created');
    }
    log.logInfo('Next', 'cd ${result.projectDirectory}');
    log.logStatus('  xcross swift doctor');
    log.logStatus('  xcross swift build');
    log.logStatus('  xcross swift run');
  }
}
