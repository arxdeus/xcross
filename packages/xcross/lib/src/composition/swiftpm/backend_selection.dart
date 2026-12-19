// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/config/project_settings.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swiftpm/backend.dart';

const _swiftBuild = 'swiftbuild';
const _nativeLegacy = 'native-legacy';

@internal
const swiftBackendNames = [_swiftBuild, _nativeLegacy];

@internal
SwiftPmBackend resolveSwiftBackend({
  ProjectSettings? settings,
  String? overrideName,
}) {
  final name = overrideName ?? settings?.read('swift_backend');
  late final source = overrideName != null || settings == null
      ? '--swift-backend'
      : '${settings.path}: swift_backend';
  return switch (name) {
    null || _swiftBuild => const SwiftBuildBackend(),
    _nativeLegacy => const NativeSwiftPmBackend(),
    _ => throw XcrossError(
      '$source must be ${swiftBackendNames.join(' or ')}, got "$name".',
    ),
  };
}
