// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/shared/ios_target.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/compose/build/compose_pack_operation.dart';
import 'package:xcross/src/shared/compose/toolchain/compose_toolchain_resolver.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_app_pack_operation.dart';
import 'package:xcross/src/shared/swiftpm/package_builder.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

@internal
abstract interface class XcrossBuildFeatures<T extends PlatformHostInterface> {
  IosTarget<T> get target;
  FlutterBuildRuntime<T> get flutterRuntime;

  /// Builds Swift packages for [target] (for example a Compose SwiftUI
  /// host's package dependencies) through the shared SwiftPM engine.
  SwiftPmPackageBuilder<T> get swiftPmBuilder;
  ComposePackOperation<T> get composeOperation;
  ComposeToolchainResolver<T> get composeResolver;
  SwiftAppTarget<T> get swiftAppTarget;
  SwiftAppPackOperation<T> get swiftAppOperation;
}
