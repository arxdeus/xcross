// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:meta/meta.dart';

@internal
abstract class ParsedCommand<Options, Result> extends Command<Result> {
  ParsedCommand() {
    populateOptions(argParser);
  }

  ArgParser populateOptions(ArgParser parser);
  Options parseOptions(ArgResults results);
  Options get options => parseOptions(argResults!);
}
