// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/cli/command_prompt.dart';
import 'package:xcross/src/shared/config/config_store.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/setup/setup_manifest.dart';
import 'package:xcross/src/shared/setup/setup_refresh.dart';
import 'package:xcross/src/shared/setup/setup_result.dart';
import 'package:xcross/src/shared/setup/setup_script.dart';
import 'package:xcross/src/shared/setup/setup_script_host.dart';

/// `xcross setup`: install host requirements with a setup script.
///
/// The script is the config's `setup:` when set, else an entry of the setup
/// manager manifest (`setup_managers:`, or the built-in `setup/managers.yaml`)
/// available on this host. Every script is shown by name, source and SHA-256
/// and needs confirmation before it runs. Toolchain directories the script
/// reports through `XCROSS_SETUP_RESULT` are saved into the config.
@internal
final class SetupCommand extends Command<void> {
  SetupCommand({
    required this.host,
    required this.createHttpClient,
    required ProcessRunner runner,
    required this.scriptHost,
    required this.commandPrompt,
    required this.configStore,
    this.setupSource,
    this.manifestSource,
    SetupScriptExecute? executeScript,
    SetupScriptDownload? download,
  }) : processRunner = runner,
       _executeScript = executeScript,
       _download = download {
    argParser
      ..addFlag(
        _refreshScriptFlag,
        negatable: false,
        help: 'Refresh the cached remote setup script without executing it.',
      )
      ..addFlag(
        _yesFlag,
        abbr: 'y',
        negatable: false,
        help:
            'Run the setup script, and every installer it asks about, '
            'without confirmation.',
      )
      ..addOption(
        _managerOption,
        help:
            'Setup manager manifest entry to run. Defaults to the one '
            'available on this host, asking when there are several.',
      );
  }

  final PlatformHostInterface host;
  final http.Client Function() createHttpClient;
  final ProcessRunner processRunner;
  final SetupScriptHost scriptHost;
  final CommandPrompt commandPrompt;
  final XcrossConfigStore configStore;
  final String? setupSource;
  final String? manifestSource;
  final SetupScriptExecute? _executeScript;
  final SetupScriptDownload? _download;

  static const _refreshScriptFlag = 'refresh-script';
  static const _yesFlag = 'yes';
  static const _managerOption = 'manager';

  @override
  String get name => 'setup';

  @override
  String get description => 'Install or verify host requirements';

  SetupScriptManager _manager(
    String source, {
    String kind = 'setup script',
    List<String>? interpreter,
  }) => SetupScriptManager(
    interpreter: interpreter,
    host: host,
    createHttpClient: createHttpClient,
    runner: processRunner,
    source: source,
    policy: scriptHost,
    kind: kind,
    execute: _executeScript,
    download: _download,
  );

  @override
  Future<void> run() async {
    final refreshOnly = argResults?[_refreshScriptFlag] as bool? ?? false;
    final configured = setupSource;
    if (configured != null) {
      if (argResults?[_managerOption] != null) {
        throw XcrossError(
          '--manager picks from the setup manager manifest, but the xcross '
          'config sets `setup:` to $configured.',
        );
      }
      if (!refreshOnly) {
        await _run(_manager(configured), refreshFirst: false);
        return;
      }
    }
    if (refreshOnly) {
      await refreshSetupScripts(
        setupScript: configured,
        manifestSource: _manifestSource,
        hostName: host.name,
        context: _context,
        scripts: _manager,
        log: processRunner.log,
      );
      return;
    }

    final manifest = await loadSetupManifest(_manifestSource, _manager);
    final manager = await _select(manifest);
    await _run(
      _manager(
        manifest.scriptSource(manager, _context),
        interpreter: manager.interpreter,
      ),
      refreshFirst: true,
    );
  }

  p.Context get _context => host.paths.context;

  String get _manifestSource => manifestSource ?? SetupManifest.defaultSource;

  Future<List<SetupManager>> _available(SetupManifest manifest) =>
      manifest.available(
        host.name,
        (executable) async => await processRunner.which(executable) != null,
      );

  Future<SetupManager> _select(SetupManifest manifest) async {
    final forHost = manifest.forHost(host.name);
    final names = forHost.map((manager) => manager.name).join(', ');
    final requested = argResults?[_managerOption] as String?;
    if (requested != null) {
      final manager = await _requested(requested, forHost, names);
      return manager;
    }

    final available = await _available(manifest);
    if (available.isEmpty) {
      throw XcrossError(
        'No setup manager is available on this ${host.name} host.\n'
        '${names.isEmpty ? 'The manifest ${manifest.source} lists none for ${host.name}.' : 'The manifest ${manifest.source} lists: $names; install one of them.'}\n'
        'Or point `setup_managers:` in the xcross config at your own '
        'manifest, or `setup:` at a setup script.',
      );
    }
    if (available.length == 1) return available.first;
    if (!commandPrompt.isInteractive) {
      final chosen = available.first;
      processRunner.log.logInfo(
        'Setup manager',
        '${chosen.name} (available: '
            '${available.map((manager) => manager.name).join(', ')}; '
            'choose another with --manager)',
      );
      return chosen;
    }
    return _ask(available);
  }

  Future<SetupManager> _requested(
    String requested,
    List<SetupManager> forHost,
    String names,
  ) async {
    final matches = forHost.where((manager) => manager.name == requested);
    if (matches.isEmpty) {
      throw XcrossError(
        'Unknown setup manager "$requested" for ${host.name}. '
        '${names.isEmpty ? 'The manifest lists none for this host.' : 'Choose one of: $names.'}',
      );
    }
    final manager = matches.first;
    for (final executable in manager.detect) {
      if (await processRunner.which(executable) == null) {
        throw XcrossError(
          '$requested needs $executable, which is not on PATH. Install '
          'it, or pick another with --manager ($names).',
        );
      }
    }
    return manager;
  }

  SetupManager _ask(List<SetupManager> available) {
    commandPrompt.write('Several setup managers can set up this host:\n');
    for (var i = 0; i < available.length; i++) {
      commandPrompt.write('  [${i + 1}] ${available[i].name}\n');
    }
    while (true) {
      final raw = commandPrompt.readLine(
        'Which one should xcross use? (1-${available.length}) ',
      );
      if (raw == null) {
        throw XcrossError('No setup manager selected (stdin closed).');
      }
      final choice = int.tryParse(raw.trim());
      if (choice != null && choice >= 1 && choice <= available.length) {
        return available[choice - 1];
      }
      commandPrompt.write('Invalid choice "${raw.trim()}".\n');
    }
  }

  Future<void> _run(
    SetupScriptManager script, {
    required bool refreshFirst,
  }) async {
    final assumeYes = argResults?[_yesFlag] as bool? ?? false;
    final result = await script.run(
      approve: (candidate) => _approve(candidate, assumeYes: assumeYes),
      assumeYes: assumeYes,
      refreshFirst: refreshFirst,
    );
    final log = processRunner.log;
    if (result == null) {
      log.logWarn('Setup script not run; nothing was changed.');
      return;
    }
    log.logDone('Setup script completed');
    await _persist(result);
  }

  Future<void> _persist(SetupResult result) async {
    if (result.isEmpty) return;
    final log = processRunner.log;
    final selected = configStore.selectedFile();
    final source = selected != null && selected.existsSync()
        ? selected.readAsStringSync()
        : '';
    final config = source.trim().isEmpty ? null : await configStore.load();
    if (config == null) {
      for (final directory in [...result.llvm, ?result.swift]) {
        log.logInfo('Tool directory', directory);
      }
      log.logWarn(
        'No xcross config exists, so these directories were not saved. '
        'Put them on PATH, or add them under `toolchains:` in a config '
        '(`xcross config`); with a config, xcross resolves Flutter only '
        'from roots.flutterSdk, FLUTTER_ROOT or tools.flutter.',
      );
      return;
    }
    final applied = result.applyTo(config.toolchains);
    if (applied.changes.isEmpty) {
      log.logTrace('Setup result matches the configured toolchains');
      return;
    }
    final file = await configStore.saveSource(
      result.editYaml(source, config.toolchains),
    );
    for (final change in applied.changes) {
      log.logInfo('Config', change);
    }
    log.logDone('Saved toolchains to ${file.path}');
  }

  bool _approve(SetupScriptApproval script, {required bool assumeYes}) {
    final log = processRunner.log;
    log.logInfo('Setup script', script.name);
    log.logInfo('Source', script.source);
    if (script.path != script.source) log.logInfo('Cached at', script.path);
    log.logInfo('SHA-256', script.sha256);
    log.logInfo('Command', script.command.join(' '));
    if (assumeYes) return true;
    if (!commandPrompt.isInteractive) {
      throw XcrossError(
        'xcross setup will not run ${script.name} without confirmation, and '
        'there is no terminal to ask.\n'
        'Review the script above, then re-run with `xcross setup --yes`.',
      );
    }
    final answer = commandPrompt
        .readLine('Run ${script.name} from ${script.source}? [y/N] ')
        ?.trim()
        .toLowerCase();
    return answer == 'y' || answer == 'yes';
  }
}
