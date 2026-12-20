// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_target.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_target.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/composition/swiftpm/backend_selection.dart';
import 'package:xcross/src/shared/config/project_settings.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/target/iphone/flutter/iphone_flutter_target.dart';
import 'package:xcross/src/target/iphone/runtime/build_features.dart';
import 'package:xcross/src/target/shared/flutter/flutter_target_build_policy.dart';
import 'package:xcross/src/target/shared/runtime/build_features.dart';
import 'package:xcross/src/target/simulator/flutter/simulator_flutter_target.dart';
import 'package:xcross/src/target/simulator/runtime/build_features.dart';

@internal
XcrossBuildFeatures<T> composeBuildFeatures<T extends PlatformHostInterface>(
  String targetPlatform,
  XcrossRuntime<T> runtime, {
  String? swiftBackend,
  bool ipa = false,
}) {
  final paths = runtime.host.paths.context;
  late final backend = resolveSwiftBackend(
    settings: ProjectSettings(
      fileSystem: runtime.host.fileSystem,
      projectRoot: paths.current,
      paths: paths,
    ),
    overrideName: swiftBackend,
  );
  return switch (targetPlatform) {
    'iphone' => IPhoneBuildFeatures(runtime, swiftBackend: backend),
    'simulator' when ipa => throw XcrossError(
      'Simulator builds cannot be packaged as an IPA.',
    ),
    'simulator' => SimulatorBuildFeatures(runtime, swiftBackend: backend),
    _ => throw XcrossError(
      'Unknown target platform "$targetPlatform". Choose iphone or simulator.',
    ),
  };
}

@internal
XcrossBuildFeatures<T> composePhysicalFeatures<T extends PlatformHostInterface>(
  XcrossRuntime<T> runtime,
) => IPhoneBuildFeatures(runtime, swiftBackend: resolveSwiftBackend());

@internal
List<FlutterTargetBuildPolicy<T>>
composeFlutterTargetPolicies<T extends PlatformHostInterface>(T host) => [
  IPhoneFlutterTarget(IPhoneTarget(host)),
  SimulatorFlutterTarget(SimulatorTarget(host)),
];
