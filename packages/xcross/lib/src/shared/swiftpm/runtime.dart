// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:darwin_sdk_kit/target/shared/ios_target.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';
import 'package:xcross/src/shared/swiftpm/artifact_capabilities.dart';
import 'package:xcross/src/shared/swiftpm/artifact_copy_policy.dart';
import 'package:xcross/src/shared/swiftpm/artifact_filesystem.dart';
import 'package:xcross/src/shared/swiftpm/artifact_identity.dart';
import 'package:xcross/src/shared/swiftpm/artifact_publication_coordinator.dart';
import 'package:xcross/src/shared/swiftpm/artifact_transport.dart';
import 'package:xcross/src/shared/swiftpm/assembly.dart';
import 'package:xcross/src/shared/swiftpm/backend.dart';
import 'package:xcross/src/shared/swiftpm/binary_layout.dart';
import 'package:xcross/src/shared/swiftpm/binary_preparation.dart';
import 'package:xcross/src/shared/swiftpm/binary_provenance.dart';
import 'package:xcross/src/shared/swiftpm/binary_recovery.dart';
import 'package:xcross/src/shared/swiftpm/build_driver.dart';
import 'package:xcross/src/shared/swiftpm/build_execution.dart';
import 'package:xcross/src/shared/swiftpm/build_plan.dart';
import 'package:xcross/src/shared/swiftpm/checkout.dart';
import 'package:xcross/src/shared/swiftpm/checkout_attributes.dart';
import 'package:xcross/src/shared/swiftpm/checkout_manifest_normalizer.dart';
import 'package:xcross/src/shared/swiftpm/dependency_preparation.dart';
import 'package:xcross/src/shared/swiftpm/extracted_artifact_recovery.dart';
import 'package:xcross/src/shared/swiftpm/filesystem.dart';
import 'package:xcross/src/shared/swiftpm/foundation.dart';
import 'package:xcross/src/shared/swiftpm/gate_execution.dart';
import 'package:xcross/src/shared/swiftpm/gate_platform.dart';
import 'package:xcross/src/shared/swiftpm/host_build_services.dart';
import 'package:xcross/src/shared/swiftpm/host_policy.dart';
import 'package:xcross/src/shared/swiftpm/host_source_normalizer.dart';
import 'package:xcross/src/shared/swiftpm/host_symlink_capability.dart';
import 'package:xcross/src/shared/swiftpm/interop_consumer_repair.dart';
import 'package:xcross/src/shared/swiftpm/librarian_resolver.dart';
import 'package:xcross/src/shared/swiftpm/module_files.dart';
import 'package:xcross/src/shared/swiftpm/network_retry.dart';
import 'package:xcross/src/shared/swiftpm/open_apple_macros.dart';
import 'package:xcross/src/shared/swiftpm/package_metadata.dart';
import 'package:xcross/src/shared/swiftpm/plan_reader.dart';
import 'package:xcross/src/shared/swiftpm/process_policy.dart';
import 'package:xcross/src/shared/swiftpm/sdk_identity.dart';
import 'package:xcross/src/shared/swiftpm/source_fallback.dart';
import 'package:xcross/src/shared/swiftpm/source_repair.dart';
import 'package:xcross/src/shared/swiftpm/toolchain.dart';
import 'package:xcross/src/target/shared/swiftpm/swiftpm_target_policy.dart';

@internal
final class SwiftPmRuntime<T extends PlatformHostInterface> {
  SwiftPmRuntime(
    this.targetPolicy,
    this.runner,
    this.sdkRepository,
    this.toolchainResolver,
    this.tools,
    this.hostPolicy,
    this.artifactFileSystem,
    this.sdkIdentity,
    this.publicationCoordinator,
    this.transport,
    this.copyPolicy,
    this.buildExecution,
    this.dependencyPreparation,
    this.checkout,
    this.checkoutAttributes,
    this.checkoutManifestNormalizer,
    this.foundation,
    this.gatePlatform,
  ) {
    if (!identical(foundation.targetPolicy, targetPolicy) ||
        !identical(foundation.runner, runner) ||
        !identical(foundation.sdkRepository, sdkRepository) ||
        !identical(foundation.toolchainResolver, toolchainResolver) ||
        !identical(foundation.tools, tools) ||
        !identical(foundation.hostPolicy, hostPolicy) ||
        !identical(foundation.artifactFileSystem, artifactFileSystem) ||
        !identical(foundation.sdkIdentity, sdkIdentity) ||
        !identical(foundation.publicationCoordinator, publicationCoordinator) ||
        !identical(foundation.transport, transport) ||
        !identical(foundation.copyPolicy, copyPolicy) ||
        !identical(foundation.checkoutAttributes, checkoutAttributes) ||
        !identical(checkout.runner, runner) ||
        !identical(checkout.fileSystem, artifactFileSystem) ||
        !identical(checkoutManifestNormalizer.fileSystem, artifactFileSystem) ||
        !identical(
          checkoutManifestNormalizer.filesystem,
          foundation.filesystem,
        )) {
      throw ArgumentError(
        'SwiftPM composition ports must share the configured foundation',
      );
    }
    if (!identical(gatePlatform.fileSystem, artifactFileSystem) ||
        !gatePlatform.matchesTarget(targetPolicy)) {
      throw ArgumentError(
        'SwiftPM gate must share the configured filesystem and target policy',
      );
    }
    hostBuildServices = foundation.hostBuildServices;
    librarianResolver = foundation.librarianResolver;
    processPolicy = foundation.processPolicy;
    sourceRepair = foundation.sourceRepair;
    toolchain = foundation.toolchain;
    macroServer = foundation.macroServer;
    planReader = foundation.planReader;
    buildPlan = foundation.buildPlan;
    consumerRepair = foundation.consumerRepair;
    networkRetry = foundation.networkRetry;
    binaryLayout = foundation.binaryLayout;
    binaryProvenance = foundation.binaryProvenance;
    binaryPreparation = foundation.binaryPreparation;
    binaryRecovery = foundation.binaryRecovery;
    extractedArtifacts = foundation.extractedArtifacts;
    packageMetadata = foundation.packageMetadata;
    filesystem = foundation.filesystem;
    symlinks = HostSymlinkCapability(host);
    sourceNormalizer = SwiftPmHostSourceNormalizer(
      fileSystem: artifactFileSystem,
    );
    moduleFiles = SwiftPmModuleFiles(fileSystem: artifactFileSystem);
    sourceFallback = SwiftPmSourceFallback<T>(
      filesystem: filesystem,
      moduleFiles: moduleFiles,
    );
    buildDriver = SwiftPmBuildDriver<T>(
      binaryLayout: binaryLayout,
      hostBuildServices: hostBuildServices,
      buildPlan: buildPlan,
      hostPolicy: hostPolicy,
      consumerRepair: consumerRepair,
      planReader: planReader,
      processPolicy: processPolicy,
      runner: runner,
      sdkIdentity: sdkIdentity,
      sdkRepository: sdkRepository,
      sourceRepair: sourceRepair,
      target: target,
      toolchain: toolchain,
      toolchainResolver: toolchainResolver,
      tools: tools,
      buildExecution: buildExecution,
      dependencyPreparation: dependencyPreparation,
    );
    assembly = SwiftPmAssembly<T>(
      hostBuildServices: hostBuildServices,
      fileSystem: artifactFileSystem,
    );
    gateExecution = foundation.gateExecution;
    artifactCapabilities = SwiftPmArtifactCapabilities<T>(
      paths: host.paths,
      fileSystem: artifactFileSystem,
      repository: sdkRepository,
      platform: gatePlatform,
      identities: SwiftPmArtifactIdentityResolver<T>(
        repository: sdkRepository,
        sdkIdentity: sdkIdentity,
        toolchain: toolchain,
      ),
    );
  }

  late final SwiftPmPlanReader planReader;
  late final SwiftPmInteropConsumerRepair<T> consumerRepair;
  final SwiftPmFoundation<T> foundation;
  final SwiftPmGatePlatform gatePlatform;
  late final SwiftPmHostBuildServices<T> hostBuildServices;
  late final SwiftPmLibrarianResolver<T> librarianResolver;
  IosTarget<T> get target => targetPolicy.target;
  final SwiftPmTargetPolicy<T> targetPolicy;
  T get host => target.host;

  final ProcessRunner<T> runner;
  final DarwinSdkRepository<T> sdkRepository;
  final DarwinToolchainResolver<T> toolchainResolver;
  final AppleToolShimResolver<T> tools;
  late final HostSymlinkCapability symlinks;
  final SwiftPmHostPolicy hostPolicy;
  final SwiftPmArtifactFileSystem artifactFileSystem;
  final SwiftPmSdkIdentity sdkIdentity;
  final SwiftPmPublicationCoordinator publicationCoordinator;
  final SwiftPmArchiveTransport transport;
  final SwiftPmArtifactCopyPolicy copyPolicy;
  final SwiftPmBuildExecution<T> buildExecution;
  final SwiftPmDependencyPreparation<T> dependencyPreparation;
  late final SwiftPmGateExecution<T> gateExecution;
  late final SwiftPmArtifactCapabilities<T> artifactCapabilities;
  late final SwiftPmBuildDriver<T> buildDriver;

  late final SwiftPmAssembly<T> assembly;
  final SwiftPmCheckout<T> checkout;
  final SwiftPmCheckoutAttributes checkoutAttributes;
  final SwiftPmCheckoutManifestNormalizer<T> checkoutManifestNormalizer;
  late final SwiftPmHostSourceNormalizer sourceNormalizer;
  late final SwiftPmModuleFiles moduleFiles;
  late final SwiftPmPackageMetadata packageMetadata;
  late final SwiftPmSourceRepair<T> sourceRepair;
  late final SwiftPmSourceFallback<T> sourceFallback;
  late final SwiftPmFilesystem<T> filesystem;
  late final SwiftPmToolchain<T> toolchain;
  late final SwiftPmNetworkRetry<T> networkRetry;
  late final SwiftPmBinaryPreparation<T> binaryPreparation;
  late final SwiftPmExtractedArtifactRecovery<T> extractedArtifacts;
  late final SwiftPmBinaryProvenance<T> binaryProvenance;
  late final SwiftPmBinaryLayout<T> binaryLayout;
  late final SwiftPmBinaryRecovery<T> binaryRecovery;
  late final OpenAppleMacrosServer<T> macroServer;
  SwiftPmBackend get backend => buildPlan.backend;
  late final SwiftPmBuildPlan<T> buildPlan;
  late final SwiftPmProcessPolicy<T> processPolicy;
}
