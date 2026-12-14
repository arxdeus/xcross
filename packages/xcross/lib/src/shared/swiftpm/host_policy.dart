// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';

@internal
abstract interface class SwiftPmHostPolicy {
  String artifactIdentity(String value);
  List<String> get packagePrefix;
  List<String> get buildPrefix;
  String get packageTool;
  String get buildTool;
  List<String> get manifestArguments;
  List<String> get buildArguments;
  List<String> get linkerArguments;
  List<String> get fingerprintArguments;
  List<String> get gitConfiguration;
  Map<String, String> get sourceEnvironment;
  Future<Map<String, String>> hostEnvironment();

  Future<bool> repairBuildPlan(
    String scratchPath,
    String targetBuildDir, {
    SwiftPmBuildConfiguration configuration = SwiftPmBuildConfiguration.debug,
  });

  List<String> selectInteropTargets(
    List<String> planned,
    Set<String> candidates,
    Set<String>? consumed,
  );

  bool get captureBuildOutput;

  /// Whether the plugins package gets a target that pre-builds the SDK's
  /// implicit Clang modules in one process before the parallel build. Only
  /// needed where implicit module locks are disabled (see
  /// `SwiftPmModuleWarmup`).
  bool get warmsImplicitModules;

  Map<String, String> bundledToolEnvironment(
    String executable,
    Map<String, String> environment,
  );
  List<String> linkerPathArguments(String path);

  Future<String> installManifestCompiler(
    PlatformHostInterface host, {
    required String directory,
    required String executable,
    required String configuration,
  });
}

/// Optional host overrides specific to release builds of Flutter plugins.
@internal
abstract interface class FlutterPluginReleasePolicy
    implements SwiftPmHostPolicy {
  List<String> get flutterPluginReleaseArguments;
}
