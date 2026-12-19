// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_target.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/compose/build/compose_pack_operation.dart';
import 'package:xcross/src/shared/compose/toolchain/compose_toolchain_resolver.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/runtime/xcross_runtime.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_app_pack_operation.dart';
import 'package:xcross/src/shared/swiftpm/backend.dart';
import 'package:xcross/src/shared/swiftpm/package_builder.dart';
import 'package:xcross/src/target/iphone/compose/iphone_compose_target.dart';
import 'package:xcross/src/target/iphone/flutter/iphone_flutter_target.dart';
import 'package:xcross/src/target/iphone/swift_app/iphone_swift_app_target.dart';
import 'package:xcross/src/target/iphone/swiftpm/iphone_swiftpm_target.dart';
import 'package:xcross/src/target/shared/compose/compose_target.dart';
import 'package:xcross/src/target/shared/runtime/build_features.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

@internal
final class IPhoneBuildFeatures<T extends PlatformHostInterface>
    implements XcrossBuildFeatures<T> {
  IPhoneBuildFeatures(this.runtime, {required this.swiftBackend})
    : target = IPhoneTarget(runtime.host);
  final XcrossRuntime<T> runtime;
  final SwiftPmBackend swiftBackend;
  @override
  final IPhoneTarget<T> target;
  @override
  late final FlutterBuildRuntime<T> flutterRuntime = runtime.flutter.build(
    IPhoneFlutterTarget(target),
    swiftBackend: swiftBackend,
  );
  @override
  late final SwiftPmPackageBuilder<T> swiftPmBuilder = runtime.swiftPm.builder(
    IPhoneSwiftPmTarget(target),
    backend: swiftBackend,
  );
  late final ComposeTarget<T> _composeTarget = IPhoneComposeTarget(
    target,
    runtime.composeHostProvider.resolve(),
  );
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
    commandLineSpiller: runtime.operations.commandLineSpiller,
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
  late final SwiftAppTarget<T> swiftAppTarget = IPhoneSwiftAppTarget(target);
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
