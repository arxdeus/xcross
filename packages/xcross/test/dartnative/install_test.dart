// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:xcross/src/composition/cli/dartnative_command.dart';

import '../cli/ios_app_install_contract.dart';

void main() {
  checkIosAppInstall(
    'DartNativeInstallCommand',
    DartNativeInstallCommand.withSeams,
  );
}
