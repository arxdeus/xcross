// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/command_policy.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';

@internal
abstract interface class SwiftPmHostPolicy {
  /// Path to the system xcrun, or null on hosts without Xcode.
  String? get xcodeSdkTool;
  String artifactIdentity(String value);
  List<String> get packagePrefix;
  List<String> get buildPrefix;
  String get packageTool;
  String get buildTool;
  List<String> get manifestArguments;
  List<String> buildArguments(SwiftPmCommandPolicy policy);

  /// Extra SwiftPM arguments for optimized builds that explicitly request -g.
  List<String> get optimizedDebugInfoArguments;
  List<String> get linkerArguments;
  List<String> get fingerprintArguments;
  List<String> get gitConfiguration;
  Map<String, String> get sourceEnvironment;

  /// Whether xcross, rather than SwiftPM, downloads and extracts the binary
  /// targets of resolved packages.
  bool get storesBinaryTargets;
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

  Future<String> installSwiftPmTool(
    PlatformHostInterface host, {
    required String name,
    required String variable,
    required String directory,
    required String executable,
    required String configuration,
  });
}
