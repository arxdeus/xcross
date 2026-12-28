// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/bundle/adhoc_signature_refresher.dart';
import 'package:xcross/src/shared/apple/bundle/apple_bundle_embedder.dart';
import 'package:xcross/src/shared/apple/bundle/apple_materialized_copy.dart';
import 'package:xcross/src/shared/apple/bundle/bundle_entitlements_embedder.dart';
import 'package:xcross/src/shared/apple/bundle/staged_directory_swap.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';

/// Declarative specification for assembling a self-contained iOS `.app` bundle
/// in a staging directory and swapping it atomically into place.
@internal
final class AppleBundleSpec {
  const AppleBundleSpec({
    required this.destinationAppPath,
    required this.executableSourcePath,
    required this.executableName,
    required this.sdkName,
    this.sdkPath,
    this.dynamicFrameworks = const [],
    this.dynamicLibraries = const [],
    this.swiftPm,
    this.extensions = const [],
    this.resourceBundles = const [],
    this.embedSwiftBackDeployLibraries = true,
    this.alignAllMachOs = true,
    this.embedsEntitlements = false,
    this.skipNonMachOEntitlementTargets = true,
    this.refreshAdHocSignatures = false,
    this.relativeEntitlements = const {},
    this.stageCustomContents,
    this.stageResourcesAndInfoPlist,
    this.validateStagedBundle,
    this.stripSymbols,
    this.postAssemble,
    this.companion,
    this.makeExecutable,
    this.onWarning,
    this.onEmbeddedEntitlement,
    this.onRefreshedSignature,
    this.invalidMachO,
  });

  final String destinationAppPath;
  final String executableSourcePath;
  final String executableName;
  final String sdkName;
  final String? sdkPath;
  final List<String> dynamicFrameworks;
  final List<String> dynamicLibraries;
  final AppleSwiftPmEmbedding? swiftPm;
  final List<AppleEmbeddedBundle> extensions;
  final List<AppleEmbeddedBundle> resourceBundles;
  final bool embedSwiftBackDeployLibraries;
  final bool alignAllMachOs;
  final bool embedsEntitlements;
  final bool skipNonMachOEntitlementTargets;
  final bool refreshAdHocSignatures;

  /// Maps bundle-relative paths (`''` for root `.app`, `'PlugIns/Ext.appex'`
  /// for embedded extensions) to expanded entitlement dictionaries.
  final Map<String, Map<String, Object?>> relativeEntitlements;

  final Future<void> Function(String stagingAppDir)? stageCustomContents;

  /// Stages target resources and writes `Info.plist` + `PkgInfo`. May return
  /// additional bundle-relative entitlements resolved after `Info.plist` is
  /// written.
  final Future<Map<String, Map<String, Object?>>> Function(
    String stagingAppDir,
  )?
  stageResourcesAndInfoPlist;

  final void Function(String stagingAppDir)? validateStagedBundle;

  /// Strips the staged binaries of a Release build. Runs before they are
  /// aligned and signed.
  final Future<void> Function(String stagingAppDir)? stripSymbols;
  final Future<void> Function(String stagingAppDir)? postAssemble;
  final DirectoryCompanion? companion;
  final void Function(String path)? makeExecutable;
  final void Function(String message)? onWarning;
  final void Function(String binaryPath)? onEmbeddedEntitlement;
  final void Function(String binaryPath)? onRefreshedSignature;
  final InvalidMachO? invalidMachO;
}

/// Shared pure-Dart `.app` bundle assembly pipeline used by Flutter, Compose,
/// and Swift/Xcode frontends.
@internal
final class AppleAppBundleAssembler {
  AppleAppBundleAssembler({
    required this.fileSystem,
    required this.paths,
    required this.copier,
    required this.log,
    DirectoryRenamer? rename,
    this.failurePolicy = SwapFailurePolicy.copyFallback,
    List<Duration>? retryDelays,
  }) : _rename = rename,
       _retryDelays =
           retryDelays ??
           const [
             Duration(milliseconds: 50),
             Duration(milliseconds: 200),
             Duration(milliseconds: 500),
             Duration(seconds: 1),
           ];

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final RecursiveDirectoryCopier copier;
  final Log log;
  final DirectoryRenamer? _rename;
  final SwapFailurePolicy failurePolicy;
  final List<Duration> _retryDelays;

  /// Stages a complete `.app` described by [spec], finalizes Mach-O binaries,
  /// and atomically swaps it into [AppleBundleSpec.destinationAppPath].
  Future<String> assemble(AppleBundleSpec spec) async {
    final swap = StagedDirectorySwap(
      fileSystem: fileSystem,
      paths: paths,
      copier: copier,
      rename: _rename,
      retryDelays: _retryDelays,
      failurePolicy: failurePolicy,
    );
    final stagingDir = await swap.createStaging(spec.destinationAppPath);
    final stagingPath = stagingDir.path;
    final markExecutable = spec.makeExecutable ?? fileSystem.makeExecutable;
    final warn = spec.onWarning ?? log.logWarn;
    final embedder = AppleBundleEmbedder(
      fileSystem: fileSystem,
      paths: paths,
      copier: copier,
      log: log,
      warn: warn,
    );

    try {
      await fileSystem.directory(stagingPath).create(recursive: true);

      final executableDest = paths.join(stagingPath, spec.executableName);
      await AppleMaterializedCopy.copyFile(
        spec.executableSourcePath,
        executableDest,
        fileSystem: fileSystem,
        paths: paths,
        log: log,
        warn: warn,
      );
      markExecutable(executableDest);

      if (spec.stageCustomContents case final stageCustom?) {
        await stageCustom(stagingPath);
      }

      if (spec.dynamicFrameworks.isNotEmpty ||
          spec.dynamicLibraries.isNotEmpty) {
        final frameworksDir = paths.join(stagingPath, 'Frameworks');
        await fileSystem.directory(frameworksDir).create(recursive: true);
        for (final framework in spec.dynamicFrameworks) {
          await embedder.copyDynamicFramework(
            framework,
            frameworksDir: frameworksDir,
          );
        }
        for (final library in spec.dynamicLibraries) {
          await embedder.copyDynamicLibrary(
            library,
            frameworksDir: frameworksDir,
          );
        }
      }

      if (spec.swiftPm case final swiftPm?) {
        await embedder.embedSwiftPm(swiftPm, appPath: stagingPath);
      }

      await embedder.embedAppExtensions(spec.extensions, appPath: stagingPath);
      await embedder.embedResourceBundles(
        spec.resourceBundles,
        appPath: stagingPath,
      );

      if (spec.embedSwiftBackDeployLibraries) {
        await embedder.embedSwiftBackDeployLibraries(
          appPath: stagingPath,
          executableName: spec.executableName,
          sdkName: spec.sdkName,
          sdkPath: spec.sdkPath,
          warn: warn,
        );
      }

      final dynamicEntitlements =
          await spec.stageResourcesAndInfoPlist?.call(stagingPath) ?? const {};
      markExecutable(executableDest);

      spec.validateStagedBundle?.call(stagingPath);
      await spec.stripSymbols?.call(stagingPath);

      if (spec.alignAllMachOs) {
        await embedder.alignAllMachOs(
          stagingPath,
          executableName: spec.executableName,
        );
      }

      if (spec.embedsEntitlements) {
        final resolvedEntitlements = <String, Map<String, Object?>>{};
        for (final entry in [
          ...spec.relativeEntitlements.entries,
          ...dynamicEntitlements.entries,
        ]) {
          final absPath = entry.key.isEmpty
              ? stagingPath
              : paths.join(stagingPath, entry.key);
          if (entry.value.isNotEmpty) {
            resolvedEntitlements[absPath] = entry.value;
          }
        }
        if (resolvedEntitlements.isNotEmpty) {
          final signed =
              await BundleEntitlementsEmbedder(
                fileSystem: fileSystem,
                paths: paths,
                log: log,
                warn: warn,
              ).embedMap(
                resolvedEntitlements,
                appPath: stagingPath,
                skipNonMachO: spec.skipNonMachOEntitlementTargets,
              );
          if (spec.onEmbeddedEntitlement case final onEmbedded?) {
            signed.forEach(onEmbedded);
          }
        }
      }

      if (spec.refreshAdHocSignatures) {
        final refreshed = await AdHocSignatureRefresher(
          fileSystem,
          paths,
          invalid: spec.invalidMachO,
        ).refresh(stagingPath, warn: warn);
        if (spec.onRefreshedSignature case final onRefreshed?) {
          refreshed.forEach(onRefreshed);
        }
      }

      if (spec.postAssemble case final postAssemble?) {
        await postAssemble(stagingPath);
      }

      await swap.swap(
        stagingDir,
        spec.destinationAppPath,
        companion: spec.companion,
      );
      return spec.destinationAppPath;
    } catch (_) {
      await swap.discard(stagingDir);
      rethrow;
    }
  }
}
