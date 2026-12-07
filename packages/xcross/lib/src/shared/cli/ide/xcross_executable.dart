// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';

@internal
final class XcrossIdeLauncher {
  XcrossIdeLauncher({
    required this.log,
    required this.host,
    required this.executable,
    this.configPath,
    this.flutterRoot,
    this.declarative = false,
  });

  final Log log;
  final PlatformHostInterface host;
  final String executable;
  final String? configPath;
  final String? flutterRoot;
  final bool declarative;

  Map<String, String> get generatedEnvironment => {
    'XCROSS_CONFIG': ?configPath,
    'FLUTTER_ROOT': ?flutterRoot,
  };

  bool get inheritParentEnvironment => !declarative;

  String resolve({required String subcommand, required String brokenFeature}) {
    if (host.paths.context.basenameWithoutExtension(executable) != 'xcross') {
      log.logWarn(
        'embedding $executable: run `xcross ide $subcommand` from the installed binary, not `dart run`, or $brokenFeature will not work',
      );
    }
    return executable;
  }
}
