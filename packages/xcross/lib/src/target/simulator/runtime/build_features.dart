// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_target.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/compose/build/compose_pack_operation.dart';
import 'package:xcross/src/shared/compose/toolchain/compose_toolchain_resolver.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_app_pack_operation.dart';
import 'package:xcross/src/shared/swiftpm/package_builder.dart';
import 'package:xcross/src/target/shared/compose/compose_target.dart';
import 'package:xcross/src/target/shared/runtime/build_features.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';
import 'package:xcross/src/target/simulator/compose/simulator_compose_target.dart';
import 'package:xcross/src/target/simulator/flutter/simulator_flutter_target.dart';
import 'package:xcross/src/target/simulator/swift_app/simulator_swift_app_target.dart';
import 'package:xcross/src/target/simulator/swiftpm/simulator_swiftpm_target.dart';

@internal
final class SimulatorBuildFeatures<T extends PlatformHostInterface>
    implements XcrossBuildFeatures<T> {
  SimulatorBuildFeatures(this.runtime) : target = SimulatorTarget(runtime.host);
  final XcrossRuntime<T> runtime;
  @override
  final SimulatorTarget<T> target;
  @override
  late final FlutterBuildRuntime<T> flutterRuntime = runtime.flutter.build(
    SimulatorFlutterTarget(target),
  );
  @override
  late final SwiftPmPackageBuilder<T> swiftPmBuilder = runtime.swiftPm.builder(
    SimulatorSwiftPmTarget(target),
  );
  late final ComposeTarget<T> _composeTarget = _resolveComposeTarget();
  ComposeTarget<T> _resolveComposeTarget() {
    final signing = runtime.composeSimulatorCapability.requireSigning();
    return SimulatorComposeTarget(
      target,
      runtime.composeHostProvider.resolve(),
      signing: signing,
    );
  }

  @override
  late final ComposePackOperation<T> composeOperation = ComposePackOperation(
    _composeTarget,
    runner: runtime.runner,
    downloader: runtime.downloader,
    processorCount: runtime.processorCount,
    log: runtime.log,
    tools: runtime.darwinToolchain,
    sdkRepository: runtime.sdkRepository,
    cacheRoot: runtime.config.roots?.konanData,
    swiftPmBuilder: () => swiftPmBuilder,
  );
  @override
  late final ComposeToolchainResolver<T> composeResolver =
      ComposeToolchainResolver(
        _composeTarget,
        runner: runtime.runner,
        downloader: runtime.downloader,
        log: runtime.log,
        tools: runtime.darwinToolchain,
        sdkRepository: runtime.sdkRepository,
        cacheRoot: runtime.config.roots?.konanData,
      );
  @override
  late final SwiftAppTarget<T> swiftAppTarget = SimulatorSwiftAppTarget(target);
  @override
  late final SwiftAppPackOperation<T> swiftAppOperation = SwiftAppPackOperation(
    swiftAppTarget,
    runner: runtime.runner,
    darwinLocations: runtime.darwinToolchain.locations,
    swiftPmBuilder: swiftPmBuilder,
    commandLineSpiller: runtime.operations.commandLineSpiller,
    sdkInstallBundle: runtime.sdkRepository.current()?.swiftSdkPath,
  );
}
