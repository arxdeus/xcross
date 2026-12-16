// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/compose/build/process_invocation.dart';
import 'package:xcross/src/shared/compose/compose_ios_constants.dart';
import 'package:xcross/src/shared/compose/project/kmp_project.dart';
import 'package:xcross/src/shared/compose/swiftpm/host_package_link.dart';
import 'package:xcross/src/shared/compose/toolchain/compose_toolchain.dart';
import 'package:xcross/src/shared/errors/errors.dart';

/// Compiler plugin arguments (`-plugin-path`, `-load-plugin-executable`)
/// that let the Runner's `swiftc` expand Apple-only macros such as SwiftUI's
/// `@State`, which no cross host has a plugin for.
@internal
typedef SwiftRunnerMacroPlugins<T extends PlatformHostInterface> =
    Future<List<String>> Function(ComposeToolchain<T> toolchain);

@internal
typedef SwiftRunnerRunChecked =
    Future<void> Function(
      String executable,
      List<String> arguments, {
      String? workingDirectory,
    });

/// The toolchain's Swift resource dir inside the Darwin SDK artifact bundle.
@internal
String swiftResourceDir(String darwinSdkBundle) =>
    darwinSwiftResourceDir(darwinSdkBundle);

/// `libclang_rt.ios.a` under
/// `.../XcodeDefault.xctoolchain/usr/lib/clang/<version>/lib/darwin/` in a
/// Darwin SDK artifact bundle, or null when that layout isn't there.
@internal
String? compilerRtIos(
  String darwinSdkBundle, {
  required HostFileSystemInterface files,
  String libraryName = 'libclang_rt.ios.a',
}) => darwinCompilerRtLibrary(
  darwinSdkBundle,
  files: files,
  libraryName: libraryName,
);

@internal
final class SwiftRunnerBuilder<T extends PlatformHostInterface> {
  SwiftRunnerBuilder(
    this.runner, {
    CommandLineSpiller? commandLineSpiller,
    SwiftRunnerMacroPlugins<T>? macroPlugins,
  }) : _runChecked = runner.runTool,
       _commandLineSpiller = commandLineSpiller,
       _macroPlugins = macroPlugins;

  const SwiftRunnerBuilder.withSeams(
    this.runner, {
    required SwiftRunnerRunChecked runChecked,
    CommandLineSpiller? commandLineSpiller,
    SwiftRunnerMacroPlugins<T>? macroPlugins,
  }) : _runChecked = runChecked,
       _commandLineSpiller = commandLineSpiller,
       _macroPlugins = macroPlugins;

  final ProcessRunner<T> runner;
  final SwiftRunnerRunChecked _runChecked;
  final CommandLineSpiller? _commandLineSpiller;
  final SwiftRunnerMacroPlugins<T>? _macroPlugins;

  Future<String> build({
    required KmpProject project,
    required String frameworkPath,
    required ComposeToolchain<T> toolchain,
    HostPackageLink? packages,
    String? deploymentTarget,
  }) async {
    _validateFramework(project, frameworkPath, runner.host.fileSystem);
    if (project.swiftSources.isEmpty) {
      throw XcrossError('No Swift sources detected for ${project.appName}.');
    }
    final fileSystem = runner.host.fileSystem;
    for (final source in project.swiftSources) {
      if (!fileSystem.file(source).existsSync()) {
        throw XcrossError('Swift source not found: $source');
      }
    }

    final nativeToolchain = toolchain.toNativeToolchain(
      commandLineSpiller: _commandLineSpiller,
    );
    final buildDir = toolchain.target.runnerDirectory(project.root, 'swift');
    await fileSystem.directory(buildDir).create(recursive: true);
    final runnerPath = p.join(buildDir, 'Runner');
    // Older xcross versions wrote generated runner sources into a
    // `Runner/` directory at this exact path, which makes ld fail with
    // "Is a directory". Clear any such stale tree before linking (#184).
    // Only a real directory is removed, never a symlink's target.
    if (!fileSystem.link(runnerPath).existsSync() &&
        fileSystem.directory(runnerPath).existsSync()) {
      await fileSystem.directory(runnerPath).delete(recursive: true);
    }
    final moduleCache = p.join(buildDir, 'swift-module-cache');
    await fileSystem.directory(moduleCache).create(recursive: true);
    final macroPlugins = await _macroPlugins?.call(toolchain) ?? const [];

    final compiler = NativeTargetCompiler<T>(
      runner: runner,
      toolchain: nativeToolchain,
      runCommand:
          (
            executable,
            arguments, {
            required toolName,
            required label,
            workingDirectory,
          }) {
            final invocation = ProcessInvocation.forHost(
              toolchain.host,
              executable,
              arguments,
            );
            return _runChecked(
              invocation.executable,
              invocation.arguments,
              workingDirectory: workingDirectory,
            );
          },
    );
    await compiler.compileAndLink(
      NativeTargetRequest(
        targetName: project.appName,
        productName: 'Runner',
        productKind: NativeTargetProductKind.application,
        minimumOsVersion:
            packages?.deploymentTarget ??
            deploymentTarget ??
            composeMinimumIosVersion,
        configuration: NativeBuildConfiguration.unspecified,
        swiftCompilationMode: SwiftCompilationMode.combinedCompileAndLink,
        intermediatesDir: buildDir,
        outputBinaryPath: runnerPath,
        swiftFiles: project.swiftSources,
        parseAsLibrary: true,
        frameworkSearchPaths: [p.dirname(frameworkPath)],
        linkedFrameworks: [project.baseName],
        macroServerArguments: macroPlugins,
        trailingPreSourceSwiftFlags: packages?.swiftcArguments ?? const [],
        otherLdFlags: packages?.pods?.linkFlags ?? const [],
        workingDirectory: project.root,
        linkObjcFlag: packages?.pods?.linkFlags.contains('-ObjC') == false,
        includeSubframeworksDir: false,
        validateMachO64Header: true,
        moduleCacheDirOverride: moduleCache,
        objectsDirOverride: buildDir,
        spillDirOverride: p.join(buildDir, 'args'),
      ),
    );
    return runnerPath;
  }
}

void _validateFramework(
  KmpProject project,
  String frameworkPath,
  HostFileSystemInterface files,
) {
  if (!files.directory(frameworkPath).existsSync()) {
    throw XcrossError('Compose framework not found: $frameworkPath');
  }
  if (!files.file(p.join(frameworkPath, project.baseName)).existsSync()) {
    throw XcrossError(
      'Compose framework binary not found: ${p.join(frameworkPath, project.baseName)}',
    );
  }
}
