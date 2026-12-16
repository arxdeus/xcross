// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/cli/ios_app_build_command.dart';
import 'package:xcross/src/shared/flutter/build/flutter_pack_operation.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/models/pack_result.dart';

/// `xcross flutter build` — build a Flutter iOS `.app` (optionally ipa).
///
/// `build` produces an unsigned bundle unless `--sign` or a distribution
/// `--export-method` is given. Otherwise signing happens on install.
@internal
final class FlutterBuildCommand<T extends PlatformHostInterface>
    extends IosAppBuildCommand<T> {
  FlutterBuildCommand(super.runtime, super.pymd);

  @visibleForTesting
  FlutterBuildCommand.withSeams(
    super.runtime,
    super.pymd, {
    required super.pack,
    required super.sign,
    required super.packageIpa,
    super.signDistribution,
  }) : super.withSeams();

  @override
  String get description => 'Build a Flutter iOS .app without Xcode.';

  @override
  String get signingHint =>
      'use --sign, xcross flutter run, or an external re-signer';

  @override
  Future<PackResult> packApp(
    FlutterBuildRuntime<T> buildRuntime,
    String projectRoot,
    FlutterBuildOptions buildOptions,
  ) => FlutterPackOperation.pack(
    runtime: buildRuntime,
    projectRoot: projectRoot,
    options: buildOptions,
  );
}
