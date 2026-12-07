// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:args/command_runner.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/cli/ide/subcommands/idea_command.dart';
import 'package:xcross/src/shared/cli/ide/subcommands/vscode_command.dart';
import 'package:xcross/src/shared/cli/ide/xcross_executable.dart';

/// `xcross ide` — parent command grouping IDE setup subcommands.
@internal
final class IdeCommand extends Command<void> {
  IdeCommand(XcrossIdeLauncher launcher) {
    addSubcommand(VscodeCommand(launcher));
    addSubcommand(IdeaCommand(launcher));
  }

  @override
  String get name => 'ide';

  @override
  String get description =>
      'Set up editor integration for Run & Debug on an iOS device.';
}
