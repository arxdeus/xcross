// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/errors/errors.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/flutter/build/ios_plugins.dart';
import 'package:xcross/src/shared/flutter/build/package_swift_draft.dart';
import 'package:xcross/src/shared/flutter/build/plugin_overrides.dart';
import 'package:xcross/src/shared/flutter/build/podspec.dart';

/// `xcross plugin shim <plugin>` drafts a SwiftPM override from its podspec.
@internal
final class PluginShimCommand extends Command<void> {
  PluginShimCommand({
    required this.fileSystem,
    required this.paths,
    required this.environment,
    required this.write,
  }) {
    argParser
      ..addOption('project', defaultsTo: '.', help: 'Flutter project folder.')
      ..addFlag(
        'global',
        negatable: false,
        help: 'Write to ~/.xcross/overrides for all projects.',
      )
      ..addFlag(
        'force',
        negatable: false,
        help: 'Replace an existing Package.swift draft.',
      );
  }

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final Map<String, String> environment;
  final void Function(String) write;

  @override
  String get name => 'shim';

  @override
  String get description =>
      'Draft a Swift package override for a plugin from its podspec.';

  @override
  String get invocation =>
      'xcross plugin shim <plugin> [--project <dir>] [--global] [--force]';

  @override
  Future<void> run() async {
    final args = argResults!;
    if (args.rest.length != 1) usageException('Pass exactly one plugin name.');
    final name = args.rest.single;
    final project = args.option('project')!;
    final metadata = fileSystem.file(
      paths.join(project, '.flutter-plugins-dependencies'),
    );
    if (!metadata.existsSync()) {
      throw CliError(
        '[plugin.no_project] No .flutter-plugins-dependencies here.\n'
        'hint: Run this in a Flutter project after "flutter pub get" or pass '
        '--project <dir>.',
      );
    }

    final plugins = await PluginDiscovery(fileSystem).discover(project);
    final matches = plugins.where((item) => item.name == name).toList();
    if (matches.isEmpty) {
      throw CliError(
        '[plugin.not_found] $name is not an iOS plugin of this project.\n'
        'hint: List them with: xcross plugin list',
      );
    }
    final plugin = matches.single;
    if (!plugin.usesCocoaPods) {
      throw CliError(
        '[plugin.no_podspec] $name has no ${paths.basename(plugin.podspecPath)}.\n'
        'hint: Write xcross_overrides/$name/Package.swift by hand.',
      );
    }

    final version = PluginOverrides.versionOf(plugin, paths);
    final podspec = Podspec.parse(
      fileSystem.file(plugin.podspecPath).readAsStringSync(),
    );
    final draft = draftPackageSwift(
      plugin: name,
      spec: podspec,
      files: _platformFiles(plugin),
      pluginVersion: version,
    );

    final String base;
    if (args.flag('global')) {
      final home = environment['HOME'] ?? environment['USERPROFILE'];
      if (home == null || home.isEmpty) {
        throw CliError(
          '[plugin.no_home] The home folder is unknown.\n'
          'hint: Set HOME (USERPROFILE on Windows) or drop --global.',
        );
      }
      base = paths.join(home, '.xcross', 'overrides');
    } else {
      base = paths.join(project, PluginOverrideLocator.projectFolder);
    }
    final folder = version == null
        ? paths.join(base, name)
        : paths.join(base, name, version);
    final output = fileSystem.file(paths.join(folder, 'Package.swift'));
    if (output.existsSync() && !args.flag('force')) {
      throw CliError(
        '[plugin.override_exists] ${output.path} already exists.\n'
        'hint: Edit it, or pass --force to replace this draft.',
      );
    }
    fileSystem.directory(folder).createSync(recursive: true);
    output.writeAsStringSync(draft.text);

    final message = StringBuffer()
      ..writeln('✔ Wrote ${output.path}')
      ..writeln(
        plugin.usesSwiftPackageManager
            ? '  (overrides the Package.swift $name ships)'
            : '  ($name ships only a podspec)',
      );
    if (draft.notes.isNotEmpty) {
      message.writeln('Review before building:');
      for (final note in draft.notes) {
        message.writeln('  • $note');
      }
    }
    message.writeln(
      'Then build: xcross flutter run --release and review the build output.',
    );
    write(message.toString());
  }

  List<String> _platformFiles(IosPlugin plugin) {
    final directory = fileSystem.directory(
      paths.join(plugin.packageRoot, plugin.platformDirectoryName),
    );
    if (!directory.existsSync()) return const [];
    final root = directory.path.replaceAll(RegExp(r'[\\/]+$'), '');
    return [
      for (final entity in directory.listSync(
        recursive: true,
        followLinks: false,
      ))
        if (fileSystem.file(entity.path).existsSync())
          (entity.path.startsWith(root)
                  ? entity.path.substring(root.length)
                  : paths.relative(entity.path, from: directory.path))
              .replaceAll(r'\', '/')
              .replaceFirst(RegExp('^/+'), ''),
    ]..sort();
  }
}

/// Parent command for plugin subcommands.
@internal
final class PluginCommand extends Command<void> {
  PluginCommand({
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    required Map<String, String> environment,
    required void Function(String) write,
  }) {
    addSubcommand(
      PluginShimCommand(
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
