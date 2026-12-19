// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/swiftpm/errors.dart';
import 'package:xcross/src/shared/swiftpm/filesystem.dart';
import 'package:xcross/src/shared/swiftpm/host_policy.dart';
import 'package:xcross/src/shared/swiftpm/ios_linker_compatibility.dart';
import 'package:xcross/src/shared/swiftpm/open_apple_macros.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';

@internal
final class SwiftPmBuildPlan<T extends PlatformHostInterface> {
  SwiftPmBuildPlan({
    required this.filesystem,
    required this.hostPolicy,
    required this.runner,
    required this.macroServer,
  });
  final SwiftPmFilesystem<T> filesystem;
  final SwiftPmHostPolicy hostPolicy;
  final ProcessRunner<T> runner;
  final OpenAppleMacrosServer<T> macroServer;

  /// Disables Clang's implicit-module lock files, whose POSIX lock
  /// protocol deadlocks competing frontends on Windows.
  ///
  /// Applied to the C/Objective-C targets and to Swift's own frontend,
  /// which builds implicit Clang modules through the same cache.
  static const List<String> noImplicitModuleLockArguments = [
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
  ];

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
    List<String> extraLinkerArguments = const [],
    List<String> extraSwiftBuildArguments = const [],
  }) {
    final hasProduct = _hasProductArgument(extraSwiftBuildArguments);
    final hasCustomRpath =
        _hasRpathArgument(extraLinkerArguments) ||
        _hasRpathArgument(extraSwiftBuildArguments);
    final darwinLinkerArguments = <String>[
      if (linkerPlatform != null && minimumOsVersion != null) ...[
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
      if (!hasCustomRpath) ...[
        '-Xswiftc',
        '-Xlinker',
        '-Xswiftc',
        '-rpath',
        '-Xswiftc',
        '-Xlinker',
        '-Xswiftc',
        '@executable_path/Frameworks',
      ],
      for (final argument in [
        ...darwinLinkerArguments,
        ...extraLinkerArguments,
      ]) ...['-Xswiftc', '-Xlinker', '-Xswiftc', argument],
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

  /// Arguments shared by Linux and Windows SwiftPM builds. SDK-owned compiler
  /// flags stay in SDK metadata; only package-specific flags belong here.
  List<String> swiftBuildArguments({
    required String packageDir,
    required String scratchPath,
    required String swiftSdksPath,
    required String iosSdk,
    required List<String> frameworkSearchPaths,
    String swiftSdkTriple = 'arm64-apple-ios',
    SwiftPmBuildConfiguration configuration = SwiftPmBuildConfiguration.debug,
    String? objectiveCCompatibilityHeader,
    String? toolchainIncludeDir,
    String? toolsetPath,
    String? linkerPath,
    List<String> interopSearchPaths = const [],
    List<String> macroServerArguments = const [],
    List<String> extraSwiftBuildArguments = const [],
  }) => [
    ...hostPolicy.buildPrefix,
    '--package-path',
    packageDir,
    // Swift 6.4 made `swiftbuild` the default build system. It only knows
    // the Apple platforms a host Xcode registers, so on a cross host it
    // rejects this build outright with 'unable to find platform for
    // iphoneos', and it drops the per-triple level from the scratch layout
    // this code reads its build description from. The native engine is what
    // supports the cross build, so ask for it rather than inherit the default.
    '--build-system',
    'native',
    '--configuration',
    configuration.directoryName,
    // A debug build with DWARF makes swift-driver plan a dSYM job for Darwin
    // targets, and that job needs a `dsymutil` no cross host is guaranteed to
    // have ("error: unableToFind(tool: \"dsymutil\")" on Linux). Nothing here
    // consumes a dSYM — only the dylibs are collected — and the Runner is
    // compiled without debug info too, so drop it instead of adding a tool
    // requirement.
    '-debug-info-format',
    'none',
    '--swift-sdks-path',
    swiftSdksPath,
    '--swift-sdk',
    swiftSdkTriple,
    if (toolsetPath != null) ...['--toolset', toolsetPath],
    '--scratch-path',
    scratchPath,
    ...hostPolicy.buildArguments,
    ...interopSearchPaths,
    ...macroServerArguments,
    // On macOS, SwiftPM's host toolchain can override the Swift SDK bundle's
    // sdkRootPath with the host MacOSX SDK. Pin the installed iPhoneOS SDK for
    // Swift imports and every C/Objective-C target so UIKit and Foundation are
    // resolved from the target platform on every host.
    '-Xswiftc',
    '-sdk',
    '-Xswiftc',
    iosSdk,
    '-Xcc',
    '-isysroot',
    '-Xcc',
    iosSdk,
    if (objectiveCCompatibilityHeader != null) ...[
      '-Xcc',
      '-include',
      '-Xcc',
      objectiveCCompatibilityHeader,
    ],
    // `<swift/bridging>` (SWIFT_NAME, SWIFT_SHARED_REFERENCE, ...) for C++
    // targets and for Swift's Clang importer, found where Apple's clang finds
    // it: after the SDK's headers.
    if (toolchainIncludeDir != null) ...[
      '-Xcc',
      '-idirafter',
      '-Xcc',
      toolchainIncludeDir,
    ],
    for (final path in frameworkSearchPaths) ...[
      '-Xswiftc',
      '-F',
      '-Xswiftc',
      path,
    ],
    for (final path in frameworkSearchPaths) ...['-Xcc', '-F', '-Xcc', path],
    // Preserve Swift #available runtime guards. Disabling availability checks
    // also removes these guards and can call newer weak-linked APIs on older
    // operating systems where those weak-linked APIs do not exist.
    // Swift uses clang as its link driver. Pin that driver too, otherwise a
    // macOS host reselects MacOSX.sdk while linking iOS plugin products.
    '-Xswiftc',
    '-Xclang-linker',
    '-Xswiftc',
    '-isysroot',
    '-Xswiftc',
    '-Xclang-linker',
    '-Xswiftc',
    iosSdk,
    ...objectiveCLinkerSwiftDriverArguments,
    ...hostPolicy.linkerArguments,
    // The link runs through the toolchain's own clang, which resolves
    // `-use-ld=lld` to the `ld64.lld` sitting next to itself, the toolchain's
    // one that refuses iOS (see [resolveLd64Lld]). `--ld-path` overrides that
    // choice with the stock LLVM linker.
    if (linkerPath != null) ...hostPolicy.linkerPathArguments(linkerPath),
    ...extraSwiftBuildArguments,
  ];
}
