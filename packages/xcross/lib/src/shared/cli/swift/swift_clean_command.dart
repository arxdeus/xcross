// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:args/command_runner.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/cli/shared/clean_paths.dart';

/// `xcross swift clean` — remove xcross Swift/Xcode build output for this
/// project.
@internal
final class SwiftCleanCommand extends Command<void> {
  SwiftCleanCommand({
    required this.host,
    required this.log,
    required this.projectRoot,
  });

  final PlatformHostInterface host;
  final Log log;
  final String projectRoot;

  @override
  String get name => 'clean';

  @override
  String get description =>
      'Clear xcross build output for this Swift/Xcode iOS project.';

  @override
  Future<void> run() async {
    CleanPaths(host, log).report(
      await cleanProject(),
      nothingFound: 'No xcross Swift build caches found',
    );
  }

  Future<List<String>> cleanProject() =>
      CleanPaths(host, log).delete(cachePaths(host, projectRoot));

  /// Project-local Swift/Xcode build directories xcross owns under [projectRoot]
  /// for both device (`build/xcross-ios`, which includes `simulator/` and
  /// `intermediates/`) and legacy simulator (`build/xcross-ios-simulator`)
  /// layouts.
  static List<String> cachePaths(
    PlatformHostInterface host,
    String projectRoot,
  ) {
    final paths = host.paths.context;
    return [
      paths.join(projectRoot, 'build', 'xcross-ios'),
      paths.join(projectRoot, 'build', 'xcross-ios-simulator'),
    ];
  }
}
