// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';
import 'package:xcross/src/shared/swiftpm/backend.dart';
import 'package:xcross/src/shared/swiftpm/errors.dart';
import 'package:xcross/src/shared/swiftpm/filesystem.dart';
import 'package:xcross/src/shared/swiftpm/host_policy.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/shared/swiftpm/ios_linker_compatibility.dart';
import 'package:xcross/src/shared/swiftpm/open_apple_macros.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_compatibility.dart';

@internal
final class SwiftPmBuildPlan<T extends PlatformHostInterface> {
  SwiftPmBuildPlan({
    required this.backend,
    required this.filesystem,
    required this.hostPolicy,
    required this.runner,
    required this.macroServer,
  });
  final SwiftPmBackend backend;
  final SwiftPmFilesystem<T> filesystem;
  final SwiftPmHostPolicy hostPolicy;
  final ProcessRunner<T> runner;
  final OpenAppleMacrosServer<T> macroServer;

  static const String planOnlyTarget = '__xcross_plan_only__';

  /// Adapts [arguments] for a single-target `--target <target>` build,
  /// stripping `--product` because SwiftPM rejects `--product` and `--target`
  /// together as mutually exclusive.
  static List<String> argumentsForTarget(
    List<String> arguments,
    String target,
  ) {
    final adapted = <String>[];
    for (var i = 0; i < arguments.length; i++) {
      final argument = arguments[i];
      if (argument == '--product' || argument == '--target') {
        i++;
        continue;
      }
      if (argument.startsWith('--product=') ||
          argument.startsWith('--target=')) {
        continue;
      }
      adapted.add(argument);
    }
    adapted.addAll(['--target', target]);
    return adapted;
  }

  /// SwiftPM arguments specific to building an executable product.
  static List<String> executableBuildArguments({
    required String productName,
    String? linkerPlatform,
    String? minimumOsVersion,
    String? sdkVersion,
    String? compilerRtLibrary,
    bool useXcodeLinker = false,
    SwiftBuildCompatibility compatibility = SwiftBuildCompatibility.current,
    List<String> extraLinkerArguments = const [],
    List<String> extraSwiftBuildArguments = const [],
  }) {
    final hasProduct = _hasProductArgument(extraSwiftBuildArguments);
    final hasCustomRpath =
        _hasRpathArgument(extraLinkerArguments) ||
        _hasRpathArgument(extraSwiftBuildArguments);
    final darwinLinkerArguments = <String>[
      if (!useXcodeLinker &&
          linkerPlatform != null &&
          minimumOsVersion != null) ...[
        '-arch',
        'arm64',
        '-platform_version',
        linkerPlatform,
        minimumOsVersion,
        sdkVersion ?? defaultDarwinSdkVersion,
      ],
      if (compilerRtLibrary != null && compilerRtLibrary.isNotEmpty)
        compilerRtLibrary,
    ];
    return [
      if (!hasProduct) ...['--product', productName],
      for (final argument in [
        if (!hasCustomRpath) ...['-rpath', '@executable_path/Frameworks'],
        ...darwinLinkerArguments,
        ...extraLinkerArguments,
      ])
        if (useXcodeLinker)
          ...compatibility.linkerArgument(argument)
        else ...[
          '-Xswiftc',
          '-Xlinker',
          '-Xswiftc',
          argument,
        ],
      ...extraSwiftBuildArguments,
    ];
  }

  static bool _hasProductArgument(List<String> arguments) => arguments.any(
    (argument) => argument == '--product' || argument.startsWith('--product='),
  );

  static bool _hasRpathArgument(List<String> arguments) => arguments.any(
    (argument) =>
        argument == '-rpath' ||
        argument.startsWith('-rpath=') ||
        argument == '-Wl,-rpath' ||
        argument.startsWith('-Wl,-rpath,'),
  );

  Future<void> recordPlan(
    String swiftBuild,
    List<String> arguments, {
    required Map<String, String> environment,
    required String label,
  }) async {
    final command = argumentsForTarget(arguments, planOnlyTarget);
    runner.log.logTrace(
      '[$label] running: ${ProcessRunner.commandLine(swiftBuild, command)}',
    );
    final result = await runner.run(
      swiftBuild,
      command,
      environment: environment,
    );
    final output = [
      result.stdout,
      result.stderr,
    ].where((part) => part.trim().isNotEmpty).join('\n');
    if (result.exitCode == 0 ||
        output.contains("no target named '$planOnlyTarget'")) {
      return;
    }
    throw SwiftPmError(
      'swift build planning failed (exit ${result.exitCode})\n$output',
    );
  }

  Future<List<String>> macroServerArguments({
    required String cacheRoot,
    required String swiftBuild,
    required Map<String, String> environment,
    String? sdkPath,
  }) async {
    final driver = runner.host.paths.context.join(
      runner.host.paths.context.dirname(swiftBuild),
      runner.hostExecutableName('swiftc'),
    );
    final build = await macroServer.ensure(
      cacheRoot: cacheRoot,
      swiftDriver: SwiftToolCommand(driver),
      swiftBuild: SwiftToolCommand(swiftBuild, hostPolicy.buildPrefix),
      sdkPath: sdkPath,
      environment: environment,
    );
    return build.swiftBuildArguments;
  }

  /// Use the same tool resolution for the capability probe and real builds.
  Future<SwiftPmBackendSetup> prepareBackend({
    required AppleToolShimResolver<T> tools,
    required String outputDir,
    required IosDeploymentTarget target,
    required String iosSdk,
    required String? sdkBundle,
    required String? linker,
    required String? clang,
    String? swiftCompiler,
    String? archiver,
  }) {
    if (sdkBundle == null) {
      return Future.value(
        SwiftPmBackendSetup(
          sdk: iosSdk,
          xcodeTarget: target,
          arguments: ['--triple', target.buildTriple, '--sdk', iosSdk],
        ),
      );
    }
    return backend.prepare<T>((
      plan: this,
      tools: tools,
      outputDir: outputDir,
      target: target,
      iosSdk: iosSdk,
      sdkBundle: sdkBundle,
      linker: linker!,
      clang: clang,
      swiftCompiler: swiftCompiler,
      archiver: archiver,
    ));
  }

  Future<String> writeObjectiveCCompatibilityHeader(String outputDir) async {
    final path = p.join(outputDir, '.xcross', 'objective-c-compatibility.h');
    await filesystem.artifactFileSystem
        .directory(p.dirname(path))
        .create(recursive: true);
    await filesystem.writeStable(
      path,
      '#ifdef __OBJC__\n#import <Foundation/Foundation.h>\n#endif\n',
    );
    return path;
  }

  /// Keeps the build cache's location out of the app: packages compile paths
  /// of their sources in through `__FILE__` and `#filePath`. Debug info of C
  /// sources keeps the real paths.
  @visibleForTesting
  static List<String> releasePathArguments(List<String> directories) => [
    for (final directory in directories)
      for (final path in {directory, directory.replaceAll(r'\', '/')}) ...[
        '-Xcc',
        '-fmacro-prefix-map=$path=SourcePackages',
        '-Xswiftc',
        '-file-prefix-map',
        '-Xswiftc',
        '$path=SourcePackages',
      ],
  ];

  /// Arguments shared by Linux and Windows SwiftPM builds. SDK-owned compiler
  /// flags stay in SDK metadata; only package-specific flags belong here.
  List<String> swiftBuildArguments({
    required String packageDir,
    required String scratchPath,
    required SwiftPmBackendSetup setup,
    required List<String> frameworkSearchPaths,
    SwiftBuildCompatibility compatibility = SwiftBuildCompatibility.current,
    SwiftPmBuildConfiguration configuration = SwiftPmBuildConfiguration.debug,
    String? toolsetPath,
    String? linkerPath,
    List<String> interopSearchPaths = const [],
    List<String> macroServerArguments = const [],
    List<String> extraSwiftBuildArguments = const [],
  }) {
    final xcodeTarget = setup.xcodeTarget;
    final iosSdk = setup.sdk;
    return [
      ...hostPolicy.buildPrefix,
      '--package-path',
      packageDir,
      '--build-system',
      backend.name,
      '--configuration',
      configuration.directoryName,
      // A debug build with DWARF makes swift-driver plan a dSYM job for Darwin
      // targets, and that job needs a `dsymutil` no cross host is guaranteed to
      // have ("error: unableToFind(tool: \"dsymutil\")" on Linux). Nothing here
      // consumes a dSYM — only the dylibs are collected — and the Runner is
      // compiled without debug info too, so drop it instead of adding a tool
      // requirement.
      if (xcodeTarget == null) ...['-debug-info-format', 'none'],
      ...setup.arguments,
      if (toolsetPath != null) ...['--toolset', toolsetPath],
      '--scratch-path',
      scratchPath,
      ...hostPolicy.buildArguments(backend.commandPolicy),
      if (configuration == SwiftPmBuildConfiguration.release)
        ...releasePathArguments([packageDir, scratchPath]),
      ...interopSearchPaths,
      ...macroServerArguments,
      if (xcodeTarget == null) ...[
        '-Xswiftc',
        '-sdk',
        '-Xswiftc',
        iosSdk,
        '-Xcc',
        '-isysroot',
        '-Xcc',
        iosSdk,
      ],
      ...setup.clangArguments,
      for (final path in frameworkSearchPaths) ...[
        '-Xswiftc',
        '-F',
        '-Xswiftc',
        path,
      ],
      for (final path in frameworkSearchPaths) ...['-Xcc', '-F', '-Xcc', path],
      // Swift Build schedules linking separately from Swift compilation.
      for (final path in frameworkSearchPaths)
        ...compatibility.linkerArgument('-F$path'),
      // Xcode adds no `@loader_path` to an app either.
      if (!extraSwiftBuildArguments.contains('--disable-local-rpath'))
        '--disable-local-rpath',
      if (xcodeTarget != null) ...[
        // Only direct linker flags reach the Xcode link task.
        for (final flag in [
          '-ObjC',
          '-headerpad_max_install_names',
          '-platform_version',
          xcodeTarget.linkerPlatform,
          xcodeTarget.version,
          darwinSdkVersion(iosSdk) ?? defaultDarwinSdkVersion,
        ])
          ...compatibility.linkerArgument(flag),
      ] else ...[
        '-Xswiftc',
        '-Xclang-linker',
        '-Xswiftc',
        '-isysroot',
        '-Xswiftc',
        '-Xclang-linker',
        '-Xswiftc',
        iosSdk,
        ...objectiveCLinkerSwiftDriverArguments,
      ],
      ...hostPolicy.linkerArguments,
      // The link runs through the toolchain's own clang, which resolves
      // `-use-ld=lld` to the `ld64.lld` sitting next to itself, the toolchain's
      // one that refuses iOS (see [resolveLd64Lld]). `--ld-path` overrides that
      // choice with the stock LLVM linker.
      if (linkerPath != null) ...hostPolicy.linkerPathArguments(linkerPath),
      ...extraSwiftBuildArguments,
    ];
  }
}
