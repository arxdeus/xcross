// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/errors/errors.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/flutter/build/ios_plugins.dart';
import 'package:xcross/src/shared/flutter/build/plugin_overrides.dart';

/// Namespace for project plugin inspection and package override commands.
@internal
final class PluginCommand extends Command<void> {
  PluginCommand({
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    required Map<String, String> environment,
    required void Function(String) write,
  }) {
    addSubcommand(
      PluginListCommand(
        fileSystem: fileSystem,
        paths: paths,
        environment: environment,
        write: write,
      ),
    );
  }

  @override
  String get name => 'plugin';

  @override
  String get description => 'List and configure project iOS plugins.';
}

/// Lists each resolved iOS plugin and how its native package is supplied.
@internal
final class PluginListCommand extends Command<void> {
  PluginListCommand({
    required this.fileSystem,
    required this.paths,
    required this.environment,
    required this.write,
  }) {
    argParser.addOption(
      'project',
      defaultsTo: '.',
      help: 'Flutter project folder.',
    );
  }

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final Map<String, String> environment;
  final void Function(String) write;

  @override
  String get name => 'list';

  @override
  String get description => 'List iOS plugins and their native build source.';

  @override
  Future<void> run() async {
    final projectRoot = argResults!.option('project')!;
    final metadata = fileSystem.file(
      paths.join(projectRoot, '.flutter-plugins-dependencies'),
    );
    if (!metadata.existsSync()) {
      throw CliError(
        '[plugin.no_project] No .flutter-plugins-dependencies here.\n'
        'hint: Run this in a Flutter project after "flutter pub get" or pass '
        '--project <dir>.',
      );
    }

    final plugins = (await PluginDiscovery(fileSystem).discover(projectRoot))
      ..sort((a, b) => a.name.compareTo(b.name));
    final overrides = PluginOverrideLocator(
      fileSystem: fileSystem,
      paths: paths,
      projectRoot: projectRoot,
      environment: environment,
    );
    final out = StringBuffer();
    var hasPodspecOnly = false;
    for (final plugin in plugins) {
      final version = PluginOverrides.versionOf(plugin, paths);
      final hasOverride = overrides.find(plugin.name, version).override != null;
      final kind = hasOverride
          ? 'override'
          : plugin.usesSwiftPackageManager
          ? 'swiftpm'
          : plugin.usesCocoaPods
          ? 'podspec only'
          : 'no iOS code';
      hasPodspecOnly |= kind == 'podspec only';
      final mark = kind == 'podspec only' ? '✖' : '✔';
      out.writeln('$mark ${plugin.name} ${version ?? ''}  ($kind)'.trimRight());
    }
    if (plugins.isEmpty) out.writeln('No iOS plugins.');
    if (hasPodspecOnly) {
      out.writeln(
        'Some plugins have a podspec but no Swift package. Create an override '
        'in xcross_overrides/<plugin> to build them with SwiftPM.',
      );
    }
    write(out.toString());
  }
}
