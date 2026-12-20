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
  @override
  List<String> buildArguments(SwiftPmCommandPolicy policy) => [
    ...manifestArguments,
    '--disable-automatic-resolution',
    '-Xswiftc',
    '-no-verify-emitted-module-interface',
    // Keep the native SwiftPM deadlock workaround local to that backend.
    if (policy is NativeCommandPolicy) ...[
      '-Xcc',
      '-Xclang',
      '-Xcc',
      '-fno-implicit-modules-use-lock',
      '-Xswiftc',
      '-Xcc',
      '-Xswiftc',
      '-Xclang',
      '-Xswiftc',
      '-Xcc',
      '-Xswiftc',
      '-fno-implicit-modules-use-lock',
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
  // SentrySwift. Keep -g but skip round-tripping debug types.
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
  @override
  Map<String, String> get sourceEnvironment => const {
    'EXPERIMENTAL_SPM_BUILDS': '1',
  };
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
  ) => consumed == null
      ? planned
      : planned
            .where(
              (target) =>
                  candidates.contains(target) || consumed.contains(target),
            )
            .toList();

  @override
  Map<String, String> bundledToolEnvironment(
    String executable,
    Map<String, String> environment,
  ) {
    final directory = p.dirname(executable);
    if (!runner.host.fileSystem
        .file(p.join(directory, runner.host.paths.executableName('xcrun')))
        .existsSync()) {
      return const {};
    }
    final old = runner.host.environment.lookup(environment, 'PATH');
    return {
      'PATH': runner.host.environment.joinPathList([
        directory,
        if (old != null && old.isNotEmpty)
          ...runner.host.environment.splitPathList(old),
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
