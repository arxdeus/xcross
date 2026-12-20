// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:darwin_sdk_kit/target/shared/ios_target.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';
import 'package:xcross/src/shared/swiftpm/backend.dart';
import 'package:xcross/src/shared/swiftpm/binary_layout.dart';
import 'package:xcross/src/shared/swiftpm/build_execution.dart';
import 'package:xcross/src/shared/swiftpm/build_plan.dart';
import 'package:xcross/src/shared/swiftpm/dependency_preparation.dart';
import 'package:xcross/src/shared/swiftpm/errors.dart';
import 'package:xcross/src/shared/swiftpm/host_build_services.dart';
import 'package:xcross/src/shared/swiftpm/host_policy.dart';
import 'package:xcross/src/shared/swiftpm/interop_consumer_repair.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/module_warmup.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/plan_reader.dart';
import 'package:xcross/src/shared/swiftpm/process_policy.dart';
import 'package:xcross/src/shared/swiftpm/product_layout.dart';
import 'package:xcross/src/shared/swiftpm/sdk_identity.dart';
import 'package:xcross/src/shared/swiftpm/source_fallback_state.dart';
import 'package:xcross/src/shared/swiftpm/source_repair.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_compatibility.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_manifest.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_workspace.dart';
import 'package:xcross/src/shared/swiftpm/toolchain.dart';

@internal
typedef SwiftPmDependencyReconciler =
    Future<Map<String, Set<String>>?> Function(
      String scratchPath,
      Map<String, Set<String>> consumedProducts,
    );

@internal
final class SwiftPmBuildDriver<T extends PlatformHostInterface> {
  SwiftPmBuildDriver({
    required this.binaryLayout,
    required this.buildPlan,
    required this.hostPolicy,
    required this.hostBuildServices,
    required this.consumerRepair,
    required this.planReader,
    required this.processPolicy,
    required this.runner,
    required this.sdkIdentity,
    required this.sdkRepository,
    required this.sourceRepair,
    required this.target,
    required this.toolchain,
    required this.toolchainResolver,
    required this.tools,
    required this.buildExecution,
    required this.dependencyPreparation,
  });
  final SwiftPmBinaryLayout<T> binaryLayout;
  final SwiftPmBuildPlan<T> buildPlan;
  final SwiftPmHostPolicy hostPolicy;
  final SwiftPmHostBuildServices<T> hostBuildServices;
  final SwiftPmInteropConsumerRepair<T> consumerRepair;
  final SwiftPmPlanReader planReader;
  final SwiftPmProcessPolicy<T> processPolicy;
  final ProcessRunner<T> runner;
  final SwiftPmSdkIdentity sdkIdentity;
  final DarwinSdkRepository<T> sdkRepository;
  final SwiftPmSourceRepair<T> sourceRepair;
  final IosTarget<T> target;
  final SwiftPmToolchain<T> toolchain;
  final DarwinToolchainResolver<T> toolchainResolver;
  final AppleToolShimResolver<T> tools;
  final SwiftPmBuildExecution<T> buildExecution;
  final SwiftPmDependencyPreparation<T> dependencyPreparation;

  // Share one probe across cache lookup, compilation and assembly. Both
  // layouts may still exist after an Xcode upgrade or downgrade.
  late final Future<SwiftBuildCompatibility> compatibility = buildPlan.backend
      .compatibility(buildPlan);

  // SwiftPM 6.2 represents a static product as a group of targets without
  // emitting the archive. Its sibling dynamic product links the same objects.
  Future<SwiftPmArchiveWriter?> get archiveWriter async {
    final xcrun = hostPolicy.xcodeSdkTool;
    if (xcrun == null ||
        await compatibility != SwiftBuildCompatibility.swift62) {
      return null;
    }
    return (String output, List<String> objects) => runner.runChecked(xcrun, [
      'libtool',
      '-static',
      '-o',
      output,
      ...objects,
    ]);
  }

  /// Cross-compiles the Swift package in [packageDir] for the selected SDK.
  Future<void> runSwiftBuild({
    required SwiftPmWorkspace workspace,
    required String packageDir,
    required String scratchPath,
    required String productName,
    required List<String> frameworkSearchPaths,
    required IosDeploymentTarget deploymentTarget,
    required Set<String> interopTargetCandidates,
    required Map<String, Set<String>> interopConsumers,
    SwiftPmBuildConfiguration configuration = SwiftPmBuildConfiguration.debug,
    bool allowModuleWarmup = true,
    bool executableProduct = false,
    List<String> extraLinkerArguments = const [],
    List<String> extraSwiftBuildArguments = const [],
    bool swiftPmArtifactJunctionCapability = false,
    bool packageLocalArtifactJunctionCapability = false,
    Map<String, Set<String>> consumedProducts = const {},
    SwiftPmDependencyReconciler? reconcileDependencies,
  }) async {
    final outputDir = workspace.packages;
    final xcrun = hostPolicy.xcodeSdkTool;
    final DarwinSdk? sdk;
    final String iosSdk;
    if (xcrun != null) {
      sdk = null;
      iosSdk = await _xcodeSdk(xcrun, deploymentTarget);
    } else {
      sdk = await _requireCompatibleSdk();
      iosSdk = sdkRepository.iosSdk(sdk, target: deploymentTarget.platform);
    }

    final usesXcodeSdk = sdk == null;
    final swiftPackage = await runner.locateTool(hostPolicy.packageTool);
    final swiftBuild = await runner.locateTool(hostPolicy.buildTool);
    final linker = usesXcodeSdk
        ? null
        : await toolchainResolver.resolveLd64Lld();
    final darwinClang = usesXcodeSdk
        ? null
        : await hostBuildServices.cCompiler(iosSdk);
    final backend = buildPlan.backend;
    final setup = await buildPlan.prepareBackend(
      tools: tools,
      outputDir: outputDir,
      target: deploymentTarget,
      sdkBundle: sdk?.swiftSdkPath,
      iosSdk: iosSdk,
      linker: linker,
      clang: darwinClang,
    );
    final toolsetPath = linker == null
        ? null
        : await toolchain.writeToolset(
            outputDir: outputDir,
            linkerPath: setup.linkAdapter ?? linker,
            librarianPath: setup.linkAdapter,
            cCompilerPath: darwinClang,
            cxxCompilerPath: await hostBuildServices.cxxCompiler(iosSdk),
          );
    final swiftSdksPath = sdk == null ? null : p.dirname(sdk.swiftSdkPath);
    final initialEnvironment = await processPolicy.swiftProcessEnvironment(
      consumedProducts: consumedProducts,
    );
    final macroServerArguments = usesXcodeSdk
        ? const <String>[]
        : await buildPlan.macroServerArguments(
            cacheRoot: workspace.cacheRoot,
            swiftBuild: swiftBuild,
            environment: initialEnvironment,
            sdkPath: iosSdk,
          );
    SwiftPmDependencyCommand dependencyCommand(
      Map<String, String> environment,
    ) => SwiftPmDependencyCommand(
      xcodeSdk: usesXcodeSdk ? iosSdk : null,
      swiftSdkTriple: usesXcodeSdk
          ? deploymentTarget.buildTriple
          : deploymentTarget.swiftSdkTriple,
      swift: swiftPackage,
      packageDir: packageDir,
      scratchPath: scratchPath,
      swiftSdksPath: swiftSdksPath,
      toolsetPath: toolsetPath,
      binaryArtifactStore: workspace.binaryArtifactStore,
      binaryArtifactFallback: workspace.binaryArtifactFallback,
      swiftPmArtifactJunctionCapability: swiftPmArtifactJunctionCapability,
      packageLocalArtifactJunctionCapability:
          packageLocalArtifactJunctionCapability,
      environment: environment,
    );
    final mode = await compatibility;
    final isSwift62 = mode == SwiftBuildCompatibility.swift62;
    final resolvedExtraArguments = executableProduct
        ? SwiftPmBuildPlan.executableBuildArguments(
            productName: productName,
            compatibility: mode,
            useXcodeLinker: usesXcodeSdk,
            linkerPlatform: deploymentTarget.linkerPlatform,
            minimumOsVersion: deploymentTarget.version,
            sdkVersion: darwinSdkVersion(iosSdk) ?? defaultDarwinSdkVersion,
            compilerRtLibrary: sdk == null
                ? null
                : deploymentTarget.compilerRuntime(
                    sdk.swiftSdkPath,
                    target.host.fileSystem,
                  ),
            extraLinkerArguments: extraLinkerArguments,
            extraSwiftBuildArguments: extraSwiftBuildArguments,
          )
        : extraSwiftBuildArguments;
    final packageResolvedFile = planReader.fileSystem.file(
      target.host.paths.context.join(packageDir, 'Package.resolved'),
    );
    final hadPackageResolved = packageResolvedFile.existsSync();
    try {
      final resolvedEnvironment = await _resolveDependencies(
        dependencyCommand,
        scratchPath: scratchPath,
        consumedProducts: consumedProducts,
        environment: initialEnvironment,
        reconcileDependencies: reconcileDependencies,
      );
      final environment = processPolicy.swiftBuildEnvironment(
        setup.platforms,
        resolvedEnvironment,
      );
      final fallbacks = reconcileDependencies == null
          ? const SwiftPmSourceFallbackState()
          : await SwiftPmSourceFallbackState.read(
              planReader.fileSystem,
              outputDir,
            );
      final warmModules = allowModuleWarmup && hostPolicy.warmsImplicitModules;
      if (warmModules) {
        await _refreshModuleWarmup(
          packageDir: packageDir,
          packagesDir: p.join(outputDir, 'Packages'),
          scratchPath: scratchPath,
          iosSdk: iosSdk,
        );
      }
      // SwiftPM 6.2 does not mark binary targets as wrapper.xcframework in
      // the PIF, so Swift Build cannot infer their framework search paths.
      final binaries = isSwift62
          ? await binaryLayout.resolvedFrameworkPaths(scratchPath)
          : const <String>{};
      final frameworks = binaries.isEmpty
          ? frameworkSearchPaths
          : {...frameworkSearchPaths, ...binaries}.toList();
      final baseArguments = buildPlan.swiftBuildArguments(
        packageDir: packageDir,
        scratchPath: scratchPath,
        compatibility: mode,
        setup: setup,
        configuration: configuration,
        frameworkSearchPaths: frameworks,
        toolsetPath: toolsetPath,
        linkerPath: linker,
        macroServerArguments: macroServerArguments,
        extraSwiftBuildArguments: resolvedExtraArguments,
      );

      final command = SwiftPmBuildCommand(
        policy: backend.commandPolicy,
        linkAdapter: setup.linkAdapter,
        executable: swiftBuild,
        arguments: baseArguments,
        environment: environment,
        scratchPath: scratchPath,
        targetBuildDir: backend.products.productsDirectory(
          scratchPath,
          deploymentTarget,
          configuration,
          compatibility: mode,
        ),
        consumerProducts: interopConsumers,
        configuration: configuration,
      );
      await sourceRepair.buildTranslatingSdkMismatch(
        () => backend.compile(
          SwiftPmCompilation<T>(
            plan: buildPlan,
            reader: planReader,
            consumerRepair: consumerRepair,
            execution: buildExecution,
            command: command,
            target: deploymentTarget,
            product: productName,
            interopTargets: interopTargetCandidates,
            fallbackModules: fallbacks.swiftModules.values
                .expand((names) => names)
                .toSet(),
            warmup: warmModules ? _warmImplicitModules : null,
          ),
        ),
      );
      final needsBinaryGraph = isSwift62 && !executableProduct;
      if (needsBinaryGraph) {
        // Swift Build's PIF can record a binary reference as "/". The package
        // graph preserves the original reference even for static targets.
        var graph = '{}';
        if (binaries.isNotEmpty) {
          final result = await runner.run(swiftPackage, [
            ...hostPolicy.packagePrefix,
            '--package-path',
            packageDir,
            '--scratch-path',
            scratchPath,
            '--triple',
            deploymentTarget.buildTriple,
            '--sdk',
            iosSdk,
            if (toolsetPath != null) ...['--toolset', toolsetPath],
            '--disable-automatic-resolution',
            'dump-pif',
          ], environment: environment);
          if (result.exitCode != 0) {
            throw SwiftPmError(
              'Cannot read SwiftPM binary dependencies: ${result.stderr.trim()}',
            );
          }
          graph = swiftBuildBinaryGraph(result.stdout, binaries);
        }
        await buildPlan.filesystem.writeStable(
          p.join(command.targetBuildDir, swiftBuildBinaryGraphName),
          graph,
        );
      }
    } finally {
      final removeTemporaryResolution =
          !allowModuleWarmup &&
          !hadPackageResolved &&
          packageResolvedFile.existsSync();
      if (removeTemporaryResolution) {
        try {
          await packageResolvedFile.delete();
        } on FileSystemException catch (error) {
          runner.log.logTrace(
            'Failed to remove temporary Package.resolved at '
            '${packageResolvedFile.path}: $error',
          );
        }
      }
    }
  }

  /// Points the warm-up target at every SDK module the resolved plugin graph
  /// imports. Runs after resolution, so the checkouts exist to be scanned.
  Future<void> _refreshModuleWarmup({
    required String packageDir,
    required String packagesDir,
    required String scratchPath,
    required String iosSdk,
  }) async {
    final modules = await SwiftPmModuleWarmup(fileSystem: planReader.fileSystem)
        .refresh(
          packageDir: packageDir,
          roots: [packagesDir, p.join(scratchPath, 'checkouts')],
          iosSdk: iosSdk,
          write: buildPlan.filesystem.writeStable,
        );
    runner.log.logTrace(
      '[module warm-up] ${modules.length} SDK modules: ${modules.join(', ')}',
    );
  }

  /// Builds the warm-up target alone, so the SDK's implicit Clang modules are
  /// compiled by one process before the parallel build reads them (see
  /// [SwiftPmModuleWarmup]).
  ///
  /// Only an optimisation: on failure the parallel build still runs and
  /// builds whatever modules are missing itself, as it did before.
  Future<void> _warmImplicitModules(SwiftPmBuildCommand command) async {
    try {
      await buildExecution.execute(
        command.withArguments(
          SwiftPmBuildPlan.argumentsForTarget(
            command.arguments,
            moduleWarmupTargetName,
          ),
        ),
      );
    } on Object catch (error) {
      runner.log.logTrace(
        '[module warm-up] failed, continuing without it: $error',
      );
    }
  }

  Future<String> _xcodeSdk(String xcrun, IosDeploymentTarget target) async {
    final name = target.platform.sdkName;
    final result = await runner.run(xcrun, ['--sdk', name, '--show-sdk-path']);
    final path = result.stdout.trim();
    if (result.exitCode != 0 || path.isEmpty) {
      throw SwiftPmError(
        'Cannot locate the Xcode $name SDK. Check xcode-select and DEVELOPER_DIR. ${result.stderr.trim()}',
      );
    }
    return path;
  }

  Future<DarwinSdk> _requireCompatibleSdk() async {
    final sdk = sdkRepository.current();
    if (sdk == null) {
      throw SwiftPmError(
        'Darwin Swift SDK not found. Run '
        '`xcross sdk install <Xcode.xip>` first.',
      );
    }
    // The bundle only compiles against the toolchain it was patched with,
    // so say so up front instead of letting Swift fail per source file with
    // hundreds of "this SDK is not supported by the compiler" errors.
    final mismatch = await sdkIdentity.hostToolchainMismatch(sdk.swiftSdkPath);
    if (mismatch != null) {
      throw SwiftPmError(sdkIdentity.mismatchGuidance(mismatch));
    }
    return sdk;
  }

  Future<Map<String, String>> _resolveDependencies(
    SwiftPmDependencyCommand Function(Map<String, String> environment)
    dependencyCommand, {
    required String scratchPath,
    required Map<String, Set<String>> consumedProducts,
    required Map<String, String> environment,
    required SwiftPmDependencyReconciler? reconcileDependencies,
  }) async {
    var consumed = consumedProducts;
    var current = environment;
    await dependencyPreparation.prepare(dependencyCommand(current));
    while (true) {
      final updated = await reconcileDependencies?.call(scratchPath, consumed);
      if (updated == null) break;
      consumed = updated;
      current = await processPolicy.swiftProcessEnvironment(
        consumedProducts: consumed,
      );
      await dependencyPreparation.prepare(dependencyCommand(current));
    }
    return current;
  }
}
