// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/binary_recovery.dart';
import 'package:xcross/src/shared/swiftpm/checkout.dart';
import 'package:xcross/src/shared/swiftpm/dependency_preparation.dart';
import 'package:xcross/src/shared/swiftpm/extracted_artifact_recovery.dart';
import 'package:xcross/src/shared/swiftpm/network_retry.dart';
import 'package:xcross/src/shared/swiftpm/package_metadata.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/process_policy.dart';

@internal
final class WindowsSwiftPmDependencyPreparation<T extends PlatformHostInterface>
    implements SwiftPmDependencyPreparation<T> {
  WindowsSwiftPmDependencyPreparation({
    required this.runner,
    required this.checkout,
    required this.metadata,
    required this.processPolicy,
    required this.networkRetry,
    required this.binaryRecovery,
    required this.extractedArtifacts,
  });
  final ProcessRunner<T> runner;
  final SwiftPmCheckout<T> checkout;
  final SwiftPmPackageMetadata metadata;
  final SwiftPmProcessPolicy<T> processPolicy;
  final SwiftPmNetworkRetry<T> networkRetry;
  final SwiftPmBinaryRecovery<T> binaryRecovery;
  final SwiftPmExtractedArtifactRecovery<T> extractedArtifacts;
  @override
  Future<void> prepare(SwiftPmDependencyCommand command) async {
    Future<void> resolve() => runner.runChecked(
      command.swift,
      processPolicy
          .swiftResolveArguments(
            packageDir: command.packageDir,
            scratchPath: command.scratchPath,
            swiftSdksPath: command.swiftSdksPath,
            toolsetPath: command.toolsetPath,
            swiftSdkTriple: command.swiftSdkTriple,
          )
          .toList(),
      environment: command.environment,
      captureAndEcho: runner.log.isVerbose,
      label: 'swift package resolve',
    );
    Future<void> resolveWithRetries() =>
        networkRetry.retryingTransientNetworkFailure(
          resolve,
          label: 'swift package resolve',
          retryable: SwiftPmNetworkRetry.isTransientResolveFailure,
        );
    final attemptState = SwiftPmBinaryAttemptState();
    final packageIdentities = await metadata.packageIdentitiesByDirectory(
      command.packageDir,
    );
    Future<bool> recover() => extractedArtifacts.stageExtractedBinaryArtifacts(
      scratchPath: command.scratchPath,
      packageIdentities: packageIdentities,
      binaryArtifactStore: command.binaryArtifactStore,
      binaryArtifactFallback: command.binaryArtifactFallback,
      attemptState: attemptState,
      packageLocalArtifactJunctionCapability:
          command.packageLocalArtifactJunctionCapability,
    );
    await binaryRecovery.resolveWithFinalBinaryRecovery(
      resolve: resolveWithRetries,
      recover: recover,
    );
    if (await checkout.materializeCheckoutSymlinks(command.scratchPath)) {
      await binaryRecovery.resolveWithFinalBinaryRecovery(
        resolve: resolveWithRetries,
        recover: recover,
      );
    }
  }
}
