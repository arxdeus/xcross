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
import 'package:xcross/src/shared/swiftpm/build_execution.dart';
import 'package:xcross/src/shared/swiftpm/build_plan.dart';
import 'package:xcross/src/shared/swiftpm/build_session.dart';
import 'package:xcross/src/shared/swiftpm/checkout.dart';
import 'package:xcross/src/shared/swiftpm/dependency_preparation.dart';
import 'package:xcross/src/shared/swiftpm/errors.dart';
import 'package:xcross/src/shared/swiftpm/host_build_services.dart';
import 'package:xcross/src/shared/swiftpm/host_policy.dart';
import 'package:xcross/src/shared/swiftpm/interop_build_recovery.dart';
import 'package:xcross/src/shared/swiftpm/interop_consumer_repair.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/manifest_target_alias.dart';
import 'package:xcross/src/shared/swiftpm/module_warmup.dart';
import 'package:xcross/src/shared/swiftpm/objc_bundle_accessors.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/plan_reader.dart';
import 'package:xcross/src/shared/swiftpm/process_policy.dart';
import 'package:xcross/src/shared/swiftpm/sdk_identity.dart';
import 'package:xcross/src/shared/swiftpm/source_repair.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_artifacts.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_destination.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_workspace.dart';
import 'package:xcross/src/shared/swiftpm/toolchain.dart';
import 'package:xcross/src/target/shared/swiftpm/swiftpm_target_policy.dart';

@internal
typedef SwiftPmDependencyReconciler =
    Future<Map<String, Set<String>>?> Function(
      String scratchPath,
      Map<String, Set<String>> consumedProducts,
    );

@internal
final class SwiftPmBuildDriver<T extends PlatformHostInterface> {
  SwiftPmBuildDriver({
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
    required this.targetPolicy,
    required this.toolchain,
    required this.toolchainResolver,
    required this.tools,
    required this.buildExecution,
    required this.dependencyPreparation,
    required this.checkout,
  });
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
  final SwiftPmTargetPolicy<T> targetPolicy;
  final SwiftPmToolchain<T> toolchain;
  final DarwinToolchainResolver<T> toolchainResolver;
  final AppleToolShimResolver<T> tools;
  final SwiftPmBuildExecution<T> buildExecution;
  final SwiftPmDependencyPreparation<T> dependencyPreparation;
  final SwiftPmCheckout<T> checkout;

  static const Map<String, String> _compilerRtLibraryNames = {
    'ios': 'libclang_rt.ios.a',
    'ios-simulator': 'libclang_rt.iossim.a',
  };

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
    final sdk = xcrun == null ? await _requireCompatibleSdk() : null;
    final iosSdk = sdk == null
        ? await _xcodeSdk(xcrun!, deploymentTarget)
        : sdkRepository.iosSdk(sdk, target: deploymentTarget.platform);
    final swiftPackage = await runner.locateTool(hostPolicy.packageTool);
    final swiftBuild = await runner.locateTool(hostPolicy.buildTool);
    final linker = sdk == null
        ? null
        : await toolchainResolver.resolveLd64Lld();
    final darwinClang = sdk == null
        ? null
        : await hostBuildServices.cCompiler(iosSdk);
    final destination = hostPolicy.usesSwiftBuild && sdk != null
        ? await SwiftBuildDestination.prepare(
            filesystem: buildPlan.filesystem,
            hostPolicy: buildPlan.hostPolicy,
            tools: tools,
            outputDir: outputDir,
            target: deploymentTarget,
            sdkBundle: sdk.swiftSdkPath,
            iosSdk: iosSdk,
            linker: linker!,
            swiftCompiler: await runner.locateTool('swiftc'),
            clang: darwinClang ?? await runner.locateTool('clang'),
            archiver: await tools.locateLlvmTool('llvm-ar'),
          )
        : null;
    final toolsetPath = linker == null
        ? null
        : await toolchain.writeToolset(
            outputDir: outputDir,
            linkerPath: destination?.linkAdapter ?? linker,
            librarianPath: destination?.linkAdapter,
            cCompilerPath: darwinClang,
            cxxCompilerPath: await hostBuildServices.cxxCompiler(iosSdk),
          );
    // A forced Foundation import would also apply to its own module scan.
    final objectiveCCompatibilityHeader = hostPolicy.usesSwiftBuild
        ? null
        : await buildPlan.writeObjectiveCCompatibilityHeader(outputDir);
    final swiftSdksPath = sdk == null ? null : p.dirname(sdk.swiftSdkPath);
    final initialEnvironment = await processPolicy.swiftProcessEnvironment(
      consumedProducts: consumedProducts,
    );
    final macroServerArguments = sdk == null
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
      xcodeSdk: sdk == null ? iosSdk : null,
      swiftSdkTriple: sdk == null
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
    final resolvedExtraArguments = executableProduct
        ? SwiftPmBuildPlan.executableBuildArguments(
            productName: productName,
            useXcodeLinker: sdk == null,
            linkerPlatform: deploymentTarget.linkerPlatform,
            minimumOsVersion: deploymentTarget.version,
            sdkVersion: darwinSdkVersion(iosSdk) ?? defaultDarwinSdkVersion,
            compilerRtLibrary: sdk == null
                ? null
                : _compilerRtLibrary(sdk, deploymentTarget),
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
        destination?.platforms,
        resolvedEnvironment,
      );
      if (allowModuleWarmup && hostPolicy.warmsImplicitModules) {
        await _refreshModuleWarmup(
          packageDir: packageDir,
          packagesDir: p.join(outputDir, 'Packages'),
          scratchPath: scratchPath,
          iosSdk: iosSdk,
        );
      }
      final baseArguments = buildPlan.swiftBuildArguments(
        packageDir: packageDir,
        scratchPath: scratchPath,
        swiftSdksPath: swiftSdksPath,
        iosSdk: destination?.sdk ?? iosSdk,
        destination: destination,
        xcodeTarget: sdk == null ? deploymentTarget : null,
        swiftSdkTriple: deploymentTarget.swiftSdkTriple,
        configuration: configuration,
        frameworkSearchPaths: frameworkSearchPaths,
        objectiveCCompatibilityHeader: objectiveCCompatibilityHeader,
        toolsetPath: toolsetPath,
        linkerPath: linker,
        macroServerArguments: macroServerArguments,
        extraSwiftBuildArguments: resolvedExtraArguments,
      );

      final (:targetBuildDir, :interopArguments) = hostPolicy.usesSwiftBuild
          ? (
              targetBuildDir: SwiftBuildArtifacts.productsDirectory(
                scratchPath,
                deploymentTarget,
                configuration,
              ),
              interopArguments: const <String>[],
            )
          : await _planBuild(
              swiftBuild: swiftBuild,
              baseArguments: baseArguments,
              environment: environment,
              scratchPath: scratchPath,
              deploymentTarget: deploymentTarget,
              configuration: configuration,
            );
      final command = SwiftPmBuildCommand(
        usesSwiftBuild: hostPolicy.usesSwiftBuild,
        executable: swiftBuild,
        arguments: [...baseArguments, ...interopArguments],
        environment: environment,
        scratchPath: scratchPath,
        targetBuildDir: targetBuildDir,
        consumerProducts: interopConsumers,
        configuration: configuration,
      );
      if (allowModuleWarmup && hostPolicy.warmsImplicitModules) {
        await _warmImplicitModules(command);
      }
      if (hostPolicy.usesSwiftBuild) {
        await sourceRepair.buildTranslatingSdkMismatch(
          () => buildExecution.execute(command),
        );
        return;
      }
      final operation = SwiftPmBuildSession<T>(
        execution: buildExecution,
        command: command,
        consumerRepair: consumerRepair,
        configuration: configuration,
        targetAlias: SwiftPmManifestTargetAlias(
          fileSystem: planReader.fileSystem,
          productName: productName,
        ),
      );

      final accessors =
          configuration == SwiftPmBuildConfiguration.release &&
              deploymentTarget.linkerPlatform == 'ios'
          ? ObjcBundleAccessors(
              files: planReader.fileSystem,
              write: buildPlan.filesystem.writeStable,
            )
          : null;
      await accessors?.refresh(targetBuildDir);
      Future<void> compile() => sourceRepair.buildTranslatingSdkMismatch(
        () =>
            SwiftPmInteropBuildRecovery<T>(
              session: operation,
              planReader: planReader,
              consumerRepair: consumerRepair,
              hostPolicy: hostPolicy,
              execution: buildExecution,
            ).build(
              targetBuildDir: targetBuildDir,
              interopTargetCandidates: interopTargetCandidates,
              productName: productName,
              skipInitialRecovery: true,
            ),
      );
      await compile();
      if (accessors != null && await accessors.refresh(targetBuildDir) > 0) {
        await compile();
      }
    } finally {
      if (!allowModuleWarmup &&
          !hadPackageResolved &&
          packageResolvedFile.existsSync()) {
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

  String? _compilerRtLibrary(
    DarwinSdk sdk,
    IosDeploymentTarget deploymentTarget,
  ) {
    final libraryName =
        _compilerRtLibraryNames[deploymentTarget.linkerPlatform];
    if (libraryName == null) return null;
    return darwinCompilerRtLibrary(
      sdk.swiftSdkPath,
      files: target.host.fileSystem,
      libraryName: libraryName,
    );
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
        SwiftPmBuildCommand(
          usesSwiftBuild: command.usesSwiftBuild,
          executable: command.executable,
          arguments: SwiftPmBuildPlan.argumentsForTarget(
            command.arguments,
            moduleWarmupTargetName,
          ),
          environment: command.environment,
          scratchPath: command.scratchPath,
          targetBuildDir: command.targetBuildDir,
          consumerProducts: command.consumerProducts,
          configuration: command.configuration,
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

  Future<({String targetBuildDir, List<String> interopArguments})> _planBuild({
    required String swiftBuild,
    required List<String> baseArguments,
    required Map<String, String> environment,
    required String scratchPath,
    required IosDeploymentTarget deploymentTarget,
    required SwiftPmBuildConfiguration configuration,
  }) async {
    await sourceRepair.buildTranslatingSdkMismatch(
      () => buildPlan.recordPlan(
        swiftBuild,
        baseArguments,
        environment: environment,
        label: 'swift build plan',
      ),
    );
    // Inspect the plan just emitted, not a directory from an earlier build.
    final targetBuildDir = planReader.resolveTargetBuildDir(
      scratchPath,
      triple: deploymentTarget.swiftSdkTriple,
      configuration: configuration.directoryName,
    );
    await hostPolicy.repairBuildPlan(
      scratchPath,
      targetBuildDir,
      configuration: configuration,
    );
    final interopArguments = planReader.plannedSwiftInteropSearchPaths(
      targetBuildDir,
    );
    // The first plan run could not carry [interopArguments], because the
    // paths it discovers are read out of the plan it produces. SwiftPM
    // records the resulting command lines in `<config>.yaml` and llbuild
    // replays them verbatim, so without a second plan run every compile
    // would execute with the pre-interop arguments no matter what this
    // build passes. Re-planning rewrites the manifest with the search
    // paths applied.
    //
    // The rewrite only has to happen when the manifest does not already
    // carry the paths. Re-planning unconditionally costs a whole extra
    // `swift build` planning process (~13s on Windows for
    // examples/flutter_example) on every build including incremental ones,
    // to reproduce a manifest that is already byte-identical.
    final needsInteropReplan =
        interopArguments.isNotEmpty &&
        !planReader.manifestCarriesInteropSearchPaths(
          scratchPath,
          interopArguments,
          configuration: configuration,
        );
    if (needsInteropReplan) {
      await sourceRepair.buildTranslatingSdkMismatch(
        () => buildPlan.recordPlan(
          swiftBuild,
          [...baseArguments, ...interopArguments],
          environment: environment,
          label: 'swift build plan (interop)',
        ),
      );
      await hostPolicy.repairBuildPlan(
        scratchPath,
        targetBuildDir,
        configuration: configuration,
      );
    }
    return (targetBuildDir: targetBuildDir, interopArguments: interopArguments);
  }
}
