// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/build/apple_native_toolchain.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/cocoapods/pod_aggregate.dart';
import 'package:xcross/src/shared/cocoapods/pod_assets.dart';
import 'package:xcross/src/shared/cocoapods/pod_build.dart';
import 'package:xcross/src/shared/cocoapods/pod_products.dart';
import 'package:xcross/src/shared/dart_ios/build_model.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';

@internal
final class InstalledPodProducts<T extends PlatformHostInterface> {
  const InstalledPodProducts({
    required this.products,
    required this.buildExtensionPods,
    required this.compiler,
    required this.output,
    required this.bundles,
    required this.resources,
  });

  final PodProducts products;
  final ExtensionPodBuilder buildExtensionPods;
  final NativeTargetCompiler<T> compiler;
  final String output;
  final List<SwiftPmResourceBundle> bundles;
  final List<SwiftPmBundleResource> resources;
}

/// Compile an already installed Pods project without invoking SDK helpers
/// or generating plugin registration code.
Future<InstalledPodProducts<T>>
buildInstalledPodProducts<T extends PlatformHostInterface>(
  DartIosBuildContext<T> context, {
  required String directory,
  required String xcframework,
  required String enginePod,
  required String outputName,
}) async {
  final runtime = context.runtime;
  final fs = runtime.host.fileSystem;
  final deployment = context.deploymentTarget;
  final sdk =
      runtime.sdkRepository.current() ??
      (throw FlutterBuildError('No Darwin Swift SDK installed.'));
  final iosSdk = runtime.sdkRepository.iosSdk(sdk, target: deployment.platform);
  final resources = darwinSwiftResourceDir(sdk.bundle);
  final compiler = NativeTargetCompiler<T>(
    runner: runtime.runner,
    createError: FlutterBuildError.new,
    toolchain: AppleNativeToolchain(
      buildPlatform: deployment.platform,
      sdkPath: iosSdk,
      sdkVersion: darwinSdkVersion(iosSdk) ?? defaultDarwinSdkVersion,
      ld64Lld: await runtime.toolchain.resolveLd64Lld(),
      commandLineSpiller: runtime.commandLineSpiller,
      sdkBundlePath: sdk.swiftSdkPath,
      swiftc: await runtime.runner.locateTool('swiftc'),
      clang: await runtime.toolchain.resolveDarwinClang(iosSdk),
      clangxx: await runtime.toolchain.resolveDarwinClang(
        iosSdk,
        name: 'clang++',
      ),
      llvmAr:
          await runtime.toolchain.locateLlvmTool('llvm-ar') ??
          await runtime.runner.which('ar'),
      swiftResourceDir: resources,
      clangBuiltinsDir: darwinClangBuiltinsDir(resources, fs),
      subframeworksDir: darwinSubframeworksDir(iosSdk),
    ),
  );
  final output = runtime.policy.buildDirectory(context.projectRoot, outputName);
  final build = fs.directory(output);
  if (build.existsSync()) await build.delete(recursive: true);
  final target =
      runtime.extensions.applicationTargetName(context.projectRoot) ?? 'Runner';
  final paths = runtime.host.paths.context;
  final file = paths.absolute(
    directory,
    'Pods',
    'Pods.xcodeproj',
    'project.pbxproj',
  );
  final project = PbxProjectReader(fs, paths).parseFile(file);
  if (project == null) {
    throw FlutterBuildError('Cannot read CocoaPods project: $file');
  }
  Future<PodProducts> compile(String name, String minimumOs, String out) =>
      buildPods(
        platform: runtime.policy.swiftAppTarget,
        runner: runtime.runner,
        compiler: compiler,
        directory: directory,
        installedProject: project,
        appTarget: name,
        enginePod: enginePod,
        configuration: context.xcodeConfiguration,
        minimumOs: minimumOs,
        output: out,
        frameworkSearchPaths: [runtime.policy.selectEngineSlice(xcframework)],
      );
  final products = await runtime.runner.log.logStep(
    'Compiling Pods.xcodeproj',
    () => compile(target, deployment.version, output),
  );
  final assets = podAssets(
    fileSystem: fs,
    directory: directory,
    appTarget: target,
    enginePod: enginePod,
    configuration: context.xcodeConfiguration,
    minimumOs: deployment.version,
  );
  var extensionIndex = 0;
  return InstalledPodProducts<T>(
    products: products,
    buildExtensionPods: (String name, String minimumOs) {
      // A single aggregate may be Runner. Never use that fallback for widgets.
      if (podAggregate(project, name, allowSingleFallback: false) == null) {
        return Future<PodProducts?>.value();
      }
      return compile(
        name,
        minimumOs,
        paths.join(output, 'extension-${extensionIndex++}'),
      );
    },
    compiler: compiler,
    output: output,
    bundles: assets.bundles,
    resources: assets.resources,
  );
}
