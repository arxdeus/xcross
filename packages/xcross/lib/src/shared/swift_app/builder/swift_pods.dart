// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/cocoapods/pod_assets.dart';
import 'package:xcross/src/shared/cocoapods/pod_build.dart';
import 'package:xcross/src/shared/cocoapods/pod_products.dart';
import 'package:xcross/src/shared/swiftpm/package_builder.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

/// Inputs shared by native and SwiftPM application builds.
final class SwiftPods {
  const SwiftPods(this.products, this.bundles, this.resources);

  final PodProducts products;
  final List<SwiftPmResourceBundle> bundles;
  final List<SwiftPmBundleResource> resources;

  List<String> get swiftBuildArguments => [
    '-Xswiftc',
    '-I${products.modulesDir}',
    for (final flag in [
      for (final path in products.headerPaths) '-I$path',
      for (final map in products.moduleMaps) '-fmodule-map-file=$map',
    ]) ...['-Xcc', flag],
  ];

  List<String> get linkerArguments => [
    ...products.libraries,
    ...products.linkFlags,
  ];

  static Future<SwiftPods?> build<T extends PlatformHostInterface>({
    required SwiftAppTarget<T> platform,
    required ProcessRunner<T> runner,
    required NativeTargetCompiler<T> compiler,
    required SwiftPmPackageBuilder<T> swiftPmBuilder,
    required String directory,
    required String appTarget,
    required String configuration,
    required String minimumOs,
    required String intermediatesDir,
    List<String>? macroArgs,
    List<String> frameworkSearchPaths = const [],
  }) async {
    final paths = runner.host.paths.context;
    final fs = runner.host.fileSystem;
    if (!fs.file(paths.join(directory, 'Podfile')).existsSync()) return null;
    final products = await buildPods(
      platform: platform,
      runner: runner,
      compiler: compiler,
      directory: directory,
      appTarget: appTarget,
      configuration: configuration,
      minimumOs: minimumOs,
      output: paths.join(intermediatesDir, 'pods', configuration),
      frameworkSearchPaths: frameworkSearchPaths,
      macroArgs:
          macroArgs ??
          (await swiftPmBuilder.macroServer(
            projectRoot: directory,
            swiftc: compiler.toolchain.swiftc!,
            sdkPath: compiler.toolchain.sdkPath,
            environment: runner.effectiveEnvironment,
          )).swiftcArguments,
    );
    final assets = podAssets(
      fileSystem: fs,
      directory: directory,
      appTarget: appTarget,
      configuration: configuration,
      minimumOs: minimumOs,
    );
    return SwiftPods(products, assets.bundles, assets.resources);
  }
}
