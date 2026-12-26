// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/host/windows/swiftpm/windows_swift_plan_repair.dart';
import 'package:xcross/src/shared/sdk/swift_environment_host.dart';
import 'package:xcross/src/shared/swiftpm/command_policy.dart';
import 'package:xcross/src/shared/swiftpm/host_policy.dart';
import 'package:xcross/src/shared/swiftpm/manifest_compiler.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';

@internal
final class WindowsSwiftPmHostPolicy implements SwiftPmHostPolicy {
  WindowsSwiftPmHostPolicy(this.runner, {required this.swiftEnvironment})
    : repairs = WindowsSwiftPlanRepair(runner);
  final ProcessRunner runner;
  final SwiftEnvironmentHostInterface swiftEnvironment;
  final WindowsSwiftPlanRepair repairs;
  @override
  String? get xcodeSdkTool => null;
  @override
  Future<Map<String, String>> hostEnvironment() =>
      swiftEnvironment.swiftEnvironment();
  @override
  String artifactIdentity(String value) => value.toLowerCase();

  @override
  List<String> get packagePrefix => const [];
  @override
  List<String> get buildPrefix => const [];
  @override
  String get packageTool => 'swift-package';
  @override
  String get buildTool => 'swift-build';

  @override
  List<String> get manifestArguments => const [
    '-Xmanifest',
    '-Xfrontend',
    '-Xmanifest',
    '-import-module',
    '-Xmanifest',
    '-Xfrontend',
    '-Xmanifest',
    'CRT',
  ];

  // Native SwiftPM needs the same deadlock workaround for standalone Clang
  // and for Clang invoked through the Swift importer.
  static const _nativeClangArguments = [
    '-Xcc',
    '-Xclang',
    '-Xcc',
    '-fno-implicit-modules-use-lock',
  ];

  @override
  List<String> buildArguments(SwiftPmCommandPolicy policy) => [
    ...manifestArguments,
    '--disable-automatic-resolution',
    '-Xswiftc',
    '-no-verify-emitted-module-interface',
    if (policy is NativeCommandPolicy) ...[
      ..._nativeClangArguments,
      for (final argument in _nativeClangArguments) ...['-Xswiftc', argument],
    ] else if (policy is SwiftBuildCommandPolicy) ...[
      // Run each dependency scan in swift-frontend rather than sharing a
      // scanner in swift-build.exe. The frontends still share the PCM cache
      // with other jobs, so leave Clang's module locks enabled.
      '-Xswiftc',
      '-nonlib-dependency-scanner',
    ],
  ];

  @override
  List<String> get linkerArguments => const [];
  // Swift 6.4 on Windows can assert in IRGenDebugInfo for optimized
  // packages such as SentrySwift. Keep -g but skip round-tripping debug types.
  @override
  List<String> get optimizedDebugInfoArguments => const [
    '-Xswiftc',
    '-Xfrontend',
    '-Xswiftc',
    '-disable-round-trip-debug-types',
  ];
  @override
  List<String> get fingerprintArguments => const [];
  @override
  List<String> get gitConfiguration => const [
    'core.symlinks',
    'false',
    'core.longpaths',
    'true',
  ];
  // Binary targets link as they do in Xcode. Their experimental source builds
  // can have a different API: sentry-cocoa 8 defines SDK_V9 there, which
  // removes `-[SentryOptions integrations]` that sentry_flutter still calls.
  @override
  Map<String, String> get sourceEnvironment => const {};
  @override
  bool get storesBinaryTargets => true;
  @override
  bool get captureBuildOutput => runner.log.isVerbose;

  /// Prime the Swift importer before parallel compilation.
  @override
  bool get warmsImplicitModules => true;

  @override
  Future<bool> repairBuildPlan(
    String scratchPath,
    String targetBuildDir, {
    SwiftPmBuildConfiguration configuration = SwiftPmBuildConfiguration.debug,
  }) => repairs.repairWindowsGeneratedBuildFiles(
    scratchPath,
    targetBuildDir,
    configuration: configuration,
  );

  @override
  List<String> selectInteropTargets(
    List<String> planned,
    Set<String> candidates,
    Set<String>? consumed,
  ) {
    if (consumed == null) return planned;

    bool needsInterop(String target) =>
        candidates.contains(target) || consumed.contains(target);
    return planned.where(needsInterop).toList();
  }

  @override
  Map<String, String> bundledToolEnvironment(
    String executable,
    Map<String, String> environment,
  ) {
    final directory = p.dirname(executable);
    final host = runner.host;
    final xcrun = p.join(directory, host.paths.executableName('xcrun'));
    if (!host.fileSystem.file(xcrun).existsSync()) return const {};

    final inheritedPath = host.environment.lookup(environment, 'PATH');
    return {
      'PATH': host.environment.joinPathList([
        directory,
        if (inheritedPath != null && inheritedPath.isNotEmpty)
          ...host.environment.splitPathList(inheritedPath),
      ]),
    };
  }

  @override
  List<String> linkerPathArguments(String path) => [
    '-Xswiftc',
    '-Xclang-linker',
    '-Xswiftc',
    '--ld-path=$path',
  ];

  @override
  Future<String> installSwiftPmTool(
    PlatformHostInterface host, {
    required String name,
    required String variable,
    required String directory,
    required String executable,
    required String configuration,
  }) async {
    final shim = host.paths.context.join(
      directory,
      host.paths.executableName(name),
    );
    await host.fileSystem
        .directory(host.paths.ioPath(directory))
        .create(recursive: true);
    await writeManifestCompilerFile(host, '$shim.policy.json', configuration);
    await copyManifestCompilerExecutable(host, executable, shim);
    return shim;
  }
}
