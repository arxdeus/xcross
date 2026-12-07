// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/tui/tui.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/cli/basic/config_tui_controller.dart';
import 'package:xcross/src/shared/config/config.dart';
import 'package:xcross/src/shared/config/config_decoder.dart';
import 'package:xcross/src/shared/config/config_store.dart';
import 'package:xcross/src/shared/errors/errors.dart';

@internal
typedef ConfigWriteLine = void Function(String value);

@internal
typedef ConfigValidateWarnings =
    Future<List<String>> Function(XcrossConfig config);

@internal
final class ConfigCommand extends Command<void> {
  ConfigCommand({
    required XcrossConfigStore store,
    required TuiTerminal terminal,
    required ConfigWriteLine writeLine,
    Map<String, String>? terminalEnvironment,
    ConfigValidateWarnings? validateWarnings,
    ConfigWriteLine? writeWarning,
  }) : _validator = XcrossConfigValidator(
         fileSystem: store.host.fileSystem,
         pathContext: store.host.paths.context,
         policy: store.policy,
       ),
       _store = store,
       _terminal = terminal,
       _writeLine = writeLine,
       _validateWarnings = validateWarnings,
       _writeWarning = writeWarning,
       _terminalEnvironment =
           terminalEnvironment ?? store.host.environment.values;

  final XcrossConfigValidator _validator;
  final XcrossConfigStore _store;
  final TuiTerminal _terminal;
  final ConfigWriteLine _writeLine;
  final Map<String, String> _terminalEnvironment;
  final ConfigValidateWarnings? _validateWarnings;
  final ConfigWriteLine? _writeWarning;

  @override
  String get name => 'config';

  @override
  String get description =>
      'Create, inspect, and validate xcross configuration.';

  @override
  Future<void> run() async {
    switch (argResults!.rest) {
      case ['show']:
        await ConfigShowCommand(store: _store, writeLine: _writeLine).run();
        return;
      case ['validate']:
        await ConfigValidateCommand(
          store: _store,
          writeLine: _writeLine,
          warnings: _validateWarnings,
          writeWarning: _writeWarning,
        ).run();
        return;
      case []:
        break;
      default:
        throw UsageException('Usage: xcross config [show|validate]', usage);
    }
    if (!_terminal.isInteractive) {
      throw XcrossError('Interactive configuration requires a TTY.');
    }
    final controller = ConfigTuiController(
      await _store.load() ?? XcrossConfig(),
      paths: _store.host.paths,
    );
    final tui = AnsiTui(terminal: _terminal, environment: _terminalEnvironment);
    await tui.run(
      render: () => controller.render(ansi: tui.useAnsi, color: tui.useColor),
      renderPlainUpdate: controller.renderPlainUpdate,
      handle: (key) => controller.handle(
        key,
        prompt: tui.prompt,
        confirm: tui.confirm,
        save: (config) async => (await _store.save(config)).path,
        validate: _validator.validate,
      ),
    );
  }
}

@internal
final class ConfigShowCommand extends Command<void> {
  ConfigShowCommand({
    required XcrossConfigStore store,
    required ConfigWriteLine writeLine,
  }) : _store = store,
       _writeLine = writeLine;

  final XcrossConfigStore _store;
  final ConfigWriteLine _writeLine;

  @override
  String get name => 'show';

  @override
  String get description => 'Print the selected xcross configuration.';

  @override
  Future<void> run() async {
    final selected = _store.selectedFile();
    final config = await _store.load();
    if (config == null || selected == null) {
      throw XcrossError('No xcross configuration found.');
    }
    _writeLine('Selected: ${selected.path}');
    _writeLine(config.toYaml().trimRight());
  }
}

@internal
final class ConfigValidateCommand extends Command<void> {
  ConfigValidateCommand({
    required XcrossConfigStore store,
    required ConfigWriteLine writeLine,
    ConfigValidateWarnings? warnings,
    ConfigWriteLine? writeWarning,
  }) : _validator = XcrossConfigValidator(
         fileSystem: store.host.fileSystem,
         pathContext: store.host.paths.context,
         policy: store.policy,
       ),
       _store = store,
       _writeLine = writeLine,
       _warnings = warnings,
       _writeWarning = writeWarning;

  final XcrossConfigValidator _validator;
  final XcrossConfigStore _store;
  final ConfigWriteLine _writeLine;
  final ConfigValidateWarnings? _warnings;
  final ConfigWriteLine? _writeWarning;

  @override
  String get name => 'validate';

  @override
  String get description => 'Validate the selected xcross configuration.';

  @override
  Future<void> run() async {
    final config = await _store.load();
    if (config == null) throw XcrossError('No xcross configuration found.');
    _validator.validate(config);
    final warnings = await _warnings?.call(config) ?? const <String>[];
    final writeWarning =
        _writeWarning ?? (value) => _writeLine('Warning: $value');
    warnings.forEach(writeWarning);
    _writeLine(switch (warnings.length) {
      0 => 'Configuration is valid.',
      1 => 'Configuration is valid, with 1 warning.',
      final count => 'Configuration is valid, with $count warnings.',
    });
  }
}
