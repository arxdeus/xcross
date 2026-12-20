// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';
import 'package:xcross/src/shared/swiftpm/build_execution.dart';
import 'package:xcross/src/shared/swiftpm/build_plan.dart';
import 'package:xcross/src/shared/swiftpm/build_session.dart';
import 'package:xcross/src/shared/swiftpm/command_policy.dart';
import 'package:xcross/src/shared/swiftpm/interop_build_recovery.dart';
import 'package:xcross/src/shared/swiftpm/interop_consumer_repair.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/manifest_target_alias.dart';
import 'package:xcross/src/shared/swiftpm/objc_bundle_accessors.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/plan_reader.dart';
import 'package:xcross/src/shared/swiftpm/product_layout.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_artifacts.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_compatibility.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_destination.dart';

/// The package engine is independent of the operating system running SwiftPM.
@internal
abstract interface class SwiftPmBackend {
  String get name;
  SwiftPmProductLayout get products;
  SwiftPmCommandPolicy get commandPolicy;

  Future<SwiftBuildCompatibility>
  compatibility<T extends PlatformHostInterface>(SwiftPmBuildPlan<T> plan);

  Future<SwiftPmBackendSetup> prepare<T extends PlatformHostInterface>(
    SwiftPmCrossToolchain<T> inputs,
  );

  List<String> libraryArguments(String product, String? linkPlanProduct);
  String? cacheManifest(
    String scratch,
    SwiftPmBuildConfiguration configuration,
  );

  Future<void> compile<T extends PlatformHostInterface>(
    SwiftPmCompilation<T> job,
  );
}

@internal
typedef SwiftPmCrossToolchain<T extends PlatformHostInterface> = ({
  SwiftPmBuildPlan<T> plan,
  AppleToolShimResolver<T> tools,
  String outputDir,
  IosDeploymentTarget target,
  String iosSdk,
  String sdkBundle,
  String linker,
  String? clang,
  String? swiftCompiler,
  String? archiver,
});

/// The arguments and tools consumed by the common package build pipeline.
@internal
final class SwiftPmBackendSetup {
  const SwiftPmBackendSetup({
    required this.sdk,
    required this.arguments,
    this.linkAdapter,
    this.platforms,
    this.clangArguments = const [],
    this.xcodeTarget,
  });

  SwiftPmBackendSetup.installed({
    required String sdk,
    required String swiftSdksPath,
    required String triple,
    String? header,
    String? sdkBundle,
  }) : this(
         sdk: sdk,
         arguments: ['--swift-sdks-path', swiftSdksPath, '--swift-sdk', triple],
         clangArguments: [
           if (header != null) ...['-Xcc', '-include', '-Xcc', header],
           if (sdkBundle != null) ...toolchainHeaderArguments(sdkBundle),
         ],
       );

  /// `<swift/bridging>` (SWIFT_NAME, SWIFT_SHARED_REFERENCE, ...) for C++
  /// targets and for Swift's Clang importer, found where Apple's clang finds
  /// it: after the SDK's headers.
  static List<String> toolchainHeaderArguments(String sdkBundle) => [
    '-Xcc',
    '-idirafter',
    '-Xcc',
    darwinToolchainIncludeDir(sdkBundle),
  ];

  final String sdk;
  final List<String> arguments;
  final List<String> clangArguments;
  final String? linkAdapter;
  final String? platforms;
  final IosDeploymentTarget? xcodeTarget;
}

/// A resolved build. Both backends use the same command, runner and warm-up.
@internal
final class SwiftPmCompilation<T extends PlatformHostInterface> {
  const SwiftPmCompilation({
    required this.plan,
    required this.reader,
    required this.consumerRepair,
    required this.execution,
    required this.command,
    required this.target,
    required this.product,
    required this.interopTargets,
    required this.fallbackModules,
    required this.warmup,
  });
  final SwiftPmBuildPlan<T> plan;
  final SwiftPmPlanReader reader;
  final SwiftPmInteropConsumerRepair<T> consumerRepair;
  final SwiftPmBuildExecution<T> execution;
  final SwiftPmBuildCommand command;
  final IosDeploymentTarget target;
  final String product;
  final Set<String> interopTargets;
  final Set<String> fallbackModules;
  final Future<void> Function(SwiftPmBuildCommand)? warmup;
}

@internal
final class SwiftBuildBackend implements SwiftPmBackend {
  const SwiftBuildBackend();
  @override
  String get name => 'swiftbuild';
  @override
  SwiftPmProductLayout get products => const SwiftBuildProductLayout();
  @override
  SwiftPmCommandPolicy get commandPolicy => const SwiftBuildCommandPolicy();

  @override
  Future<SwiftBuildCompatibility> compatibility<
    T extends PlatformHostInterface
  >(SwiftPmBuildPlan<T> plan) async {
    final host = plan.hostPolicy;
    if (host.xcodeSdkTool == null) return SwiftBuildCompatibility.current;
    final swift = await plan.runner.locateTool(host.buildTool);
    final result = await plan.runner.run(swift, [
      ...host.buildPrefix,
      '--version',
    ]);
    return SwiftBuildCompatibility.fromVersion(result.stdout);
  }

  // Swift Build scans Foundation itself, so a forced import would be recursive.
  @override
  Future<SwiftPmBackendSetup> prepare<T extends PlatformHostInterface>(
    SwiftPmCrossToolchain<T> inputs,
  ) async {
    final runner = inputs.plan.runner;
    final destination = await SwiftBuildDestination.prepare(
      filesystem: inputs.plan.filesystem,
      hostPolicy: inputs.plan.hostPolicy,
      tools: inputs.tools,
      outputDir: inputs.outputDir,
      target: inputs.target,
      sdkBundle: inputs.sdkBundle,
      iosSdk: inputs.iosSdk,
      linker: inputs.linker,
      swiftCompiler: inputs.swiftCompiler ?? await runner.locateTool('swiftc'),
      clang: inputs.clang ?? await runner.locateTool('clang'),
      archiver: inputs.archiver ?? await inputs.tools.locateLlvmTool('llvm-ar'),
    );
    return SwiftPmBackendSetup(
      sdk: destination.sdk,
      platforms: destination.platforms,
      linkAdapter: destination.linkAdapter,
      arguments: [
        '--triple',
        destination.triple,
        '--sdk',
        destination.sdk,
        '-Xswiftc',
        '-resource-dir',
        '-Xswiftc',
        destination.resources,
        '-Xswiftc',
        '-Xfrontend',
        '-Xswiftc',
        '-enable-cross-import-overlays',
      ],
      clangArguments: SwiftPmBackendSetup.toolchainHeaderArguments(
        inputs.sdkBundle,
      ),
    );
  }

  // Building the entire package emits both the archive and its sibling link plan.
  @override
  List<String> libraryArguments(String product, String? linkPlanProduct) =>
      const [];

  @override
  String? cacheManifest(
    String scratch,
    SwiftPmBuildConfiguration configuration,
  ) => null;

  @override
  Future<void> compile<T extends PlatformHostInterface>(
    SwiftPmCompilation<T> job,
  ) async {
    final command = job.command;
    await job.warmup?.call(command);
    if (job.fallbackModules.isEmpty) {
      await job.execution.execute(command);
      return;
    }

    // The dependency scanner must see the Swift half of a source fallback
    // before it imports Objective-C declarations referring to those types.
    for (final module in job.fallbackModules) {
      await job.execution.execute(
        command.withArguments(
          SwiftPmBuildPlan.argumentsForTarget(command.arguments, module),
        ),
      );
    }
    final artifacts = SwiftBuildArtifacts(
      command.targetBuildDir,
      job.reader.fileSystem,
    );
    await job.execution.execute(
      command.withArguments([
        ...command.arguments,
        ...artifacts.interopArguments(job.target, job.fallbackModules),
      ]),
    );
  }
}

@internal
final class NativeSwiftPmBackend implements SwiftPmBackend {
  const NativeSwiftPmBackend();
  @override
  String get name => 'native';
  @override
  SwiftPmProductLayout get products => const NativeProductLayout();
  @override
  SwiftPmCommandPolicy get commandPolicy => const NativeCommandPolicy();

  @override
  Future<SwiftBuildCompatibility> compatibility<
    T extends PlatformHostInterface
  >(SwiftPmBuildPlan<T> plan) async => SwiftBuildCompatibility.current;

  @override
  Future<SwiftPmBackendSetup> prepare<T extends PlatformHostInterface>(
    SwiftPmCrossToolchain<T> inputs,
  ) async => SwiftPmBackendSetup.installed(
    sdk: inputs.iosSdk,
    swiftSdksPath: p.dirname(inputs.sdkBundle),
    triple: inputs.target.swiftSdkTriple,
    header: await inputs.plan.writeObjectiveCCompatibilityHeader(
      inputs.outputDir,
    ),
    sdkBundle: inputs.sdkBundle,
  );

  @override
  List<String> libraryArguments(String product, String? linkPlanProduct) =>
      linkPlanProduct == null ? const [] : ['--product', product];

  @override
  String cacheManifest(
    String scratch,
    SwiftPmBuildConfiguration configuration,
  ) => p.join(scratch, configuration.manifestName);

  @override
  Future<void> compile<T extends PlatformHostInterface>(
    SwiftPmCompilation<T> job,
  ) async {
    final command = await _plan(job);
    await job.warmup?.call(command);
    final session = SwiftPmBuildSession<T>(
      execution: job.execution,
      command: command,
      consumerRepair: job.consumerRepair,
      configuration: command.configuration,
      targetAlias: SwiftPmManifestTargetAlias(
        fileSystem: job.reader.fileSystem,
        productName: job.product,
      ),
    );
    final needsBundleAccessors =
        command.configuration == SwiftPmBuildConfiguration.release &&
        job.target.linkerPlatform == 'ios';
    final accessors = needsBundleAccessors
        ? ObjcBundleAccessors(
            files: job.reader.fileSystem,
            write: job.plan.filesystem.writeStable,
          )
        : null;
    final recovery = SwiftPmInteropBuildRecovery<T>(
      session: session,
      planReader: job.reader,
      consumerRepair: job.consumerRepair,
      hostPolicy: job.plan.hostPolicy,
      execution: job.execution,
    );
    Future<void> build() => recovery.build(
      targetBuildDir: command.targetBuildDir,
      interopTargetCandidates: job.interopTargets,
      productName: job.product,
      skipInitialRecovery: true,
    );
    await accessors?.refresh(command.targetBuildDir);
    await build();
    if (accessors == null) return;

    final updatedAccessors = await accessors.refresh(command.targetBuildDir);
    if (updatedAccessors > 0) await build();
  }

  Future<SwiftPmBuildCommand> _plan<T extends PlatformHostInterface>(
    SwiftPmCompilation<T> job,
  ) async {
    final command = job.command;
    Future<void> record(List<String> arguments, String label) =>
        job.plan.recordPlan(
          command.executable,
          arguments,
          environment: command.environment,
          label: label,
        );
    await record(command.arguments, 'swift build plan');
    final directory = job.reader.resolveTargetBuildDir(
      command.scratchPath,
      triple: job.target.swiftSdkTriple,
      configuration: command.configuration.directoryName,
    );
    Future<bool> repair() => job.plan.hostPolicy.repairBuildPlan(
      command.scratchPath,
      directory,
      configuration: command.configuration,
    );
    await repair();
    final interop = job.reader.plannedSwiftInteropSearchPaths(directory);
    final planned = command.withArguments([
      ...command.arguments,
      ...interop,
    ], targetBuildDir: directory);
    // llbuild replays the YAML verbatim. Re-record only when newly discovered
    // interop paths are missing from the plan.
    final missingInteropPaths =
        interop.isNotEmpty &&
        !job.reader.manifestCarriesInteropSearchPaths(
          command.scratchPath,
          interop,
          configuration: command.configuration,
        );
    if (missingInteropPaths) {
      await record(planned.arguments, 'swift build plan (interop)');
      await repair();
    }
    return planned;
  }
}
