// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/cli/flutter_app_pack.dart';
import 'package:xcross/src/composition/cli/ios_app_install_command.dart';

@internal
final class FlutterInstallCommand<T extends PlatformHostInterface>
    extends IosAppInstallCommand<T>
    with FlutterAppPack<T> {
  FlutterInstallCommand(super.runtime, super.pymd);

  @visibleForTesting
  FlutterInstallCommand.withSeams(
    super.runtime,
    super.pymd, {
    required super.pack,
    required super.installDevice,
  }) : super.withSeams();

  @override
  String get description =>
      'Build, sign, and install a persistent Flutter iOS app on a device.';
}
