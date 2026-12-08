import 'dart:convert';

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/flutter/project/pubspec_version.dart';

/// `xcross project`: settings read from the current project directory.
@internal
final class ProjectCommand extends Command<void> {
  ProjectCommand({
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    required String Function() projectRoot,
    required void Function(String text) write,
  }) {
    addSubcommand(
      ProjectVersionCommand(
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
  String get description => 'Show or change settings saved with the project.';
}

@internal
final class ProjectVersionCommand extends Command<void> {
  ProjectVersionCommand({
    required this.fileSystem,
    required this.paths,
    required this.projectRoot,
    required this.write,
  }) {
    argParser
      ..addOption(
        'build',
        valueHelp: 'n',
        help: 'Set the build number (CFBundleVersion).',
      )
      ..addOption(
        'bump',
        allowed: [for (final part in VersionPart.values) part.name],
        help: 'Raise a version part by one; version bumps also raise build.',
      )
      ..addFlag('json', negatable: false, help: 'Print one JSON object.');
  }

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final String Function() projectRoot;
  final void Function(String text) write;

  @override
  String get name => 'version';

  @override
  String get description =>
      "Show or change the app's version and build number in pubspec.yaml.";

  @override
  String get invocation =>
      'xcross project version [<x.y.z>[+<n>]] [--build <n>] '
      '[--bump major|minor|patch|build]';

  @override
  Future<void> run() async {
    final results = argResults!;
    final rest = results.rest;
    final buildText = results.option('build');
    final bump = results.option('bump');
    if (rest.length > 1) usageException('Pass at most one version.');
    if (bump != null && (rest.isNotEmpty || buildText != null)) {
      usageException('Pass --bump alone, or a version and --build.');
    }

    final pubspecPath = paths.join(projectRoot(), 'pubspec.yaml');
    final pubspec = fileSystem.file(pubspecPath);
    if (!pubspec.existsSync()) {
      throw XcrossError(
        'No pubspec.yaml here: run `xcross project version` in the Flutter '
        'project.',
      );
    }
    final text = pubspec.readAsStringSync();
    final current = PubspecVersion.read(text);
    PubspecVersion? next;
    if (bump != null) {
      next = (current ?? const PubspecVersion('1.0.0', 0)).bump(
        VersionPart.values.byName(bump),
      );
    } else if (rest.isNotEmpty || buildText != null) {
      var name = current?.name ?? '1.0.0';
      var build = current?.build;
      if (rest.isNotEmpty) {
        final given = PubspecVersion.parse(rest.single);
        if (given == null) {
          usageException(
            'The version must be up to three numbers (1.2.3), optionally '
            'with +<build>, not "${rest.single}".',
          );
        }
        name = given.name;
        build = given.build ?? build;
      }
      if (buildText != null) {
        final number = int.tryParse(buildText.trim());
        if (number == null || number < 1) {
          usageException(
            'The build number must be a whole number of 1 or more, not '
            '"$buildText".',
          );
        }
        build = number;
      }
      next = PubspecVersion(name, build);
    }

    final changed = next != null && next.text != current?.text;
    if (changed) pubspec.writeAsStringSync(PubspecVersion.write(text, next));
    final shown = next ?? current;
    if (results.flag('json')) {
      write(
        '${jsonEncode({'v': 1, 'type': 'project_version', 'version': shown?.name, 'build': shown?.build, 'previous': changed ? current?.text : null, 'changed': changed, 'pubspec': pubspecPath})}\n',
      );
      return;
    }
    if (shown == null) {
      write(
        'pubspec.yaml has no version: line. Set one with '
        '`xcross project version 1.0.0+1`.\n',
      );
      return;
    }
    write('Version  ${shown.name}\n');
    write('Build    ${shown.build ?? '(none: iOS uses 1)'}\n');
    if (changed) {
      write(
        'Saved in pubspec.yaml (was '
        '${current == null ? 'not set' : current.text}).\n',
      );
    }
  }
}
