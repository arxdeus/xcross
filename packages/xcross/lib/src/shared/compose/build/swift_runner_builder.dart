// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/compose/build/mach_o_validator.dart';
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
String swiftResourceDir(String darwinSdkBundle) => p.join(
  darwinSdkBundle,
  'Developer',
  'Toolchains',
  'XcodeDefault.xctoolchain',
  'usr',
  'lib',
  'swift',
);

const _iosMinimumVersion = composeMinimumIosVersion;

@internal
final class SwiftRunnerBuilder<T extends PlatformHostInterface> {
  SwiftRunnerBuilder(this.runner, {SwiftRunnerMacroPlugins<T>? macroPlugins})
    : _runChecked = runner.runTool,
      _macroPlugins = macroPlugins;

  const SwiftRunnerBuilder.withSeams(
    this.runner, {
    required SwiftRunnerRunChecked runChecked,
    SwiftRunnerMacroPlugins<T>? macroPlugins,
  }) : _runChecked = runChecked,
       _macroPlugins = macroPlugins;

  final ProcessRunner<T> runner;
  final SwiftRunnerRunChecked _runChecked;
  final SwiftRunnerMacroPlugins<T>? _macroPlugins;

  Future<String> build({
    required KmpProject project,
    required String frameworkPath,
    required ComposeToolchain<T> toolchain,
    HostPackageLink? packages,
  }) async {
    _validateFramework(project, frameworkPath, runner.host.fileSystem);
    if (project.swiftSources.isEmpty) {
      throw XcrossError('No Swift sources detected for ${project.appName}.');
    }
    for (final source in project.swiftSources) {
      if (!runner.host.fileSystem.file(source).existsSync()) {
        throw XcrossError('Swift source not found: $source');
      }
    }
    final iphoneSdk = _iphoneSdk(toolchain);
    final buildDir = toolchain.target.runnerDirectory(project.root, 'swift');
    await runner.host.fileSystem.directory(buildDir).create(recursive: true);
    final runnerPath = p.join(buildDir, 'Runner');
    // Older xcross versions wrote generated runner sources into a
    // `Runner/` directory at this exact path, which makes ld fail with
    // "Is a directory". Clear any such stale tree before linking (#184).
    // Only a real directory is removed, never a symlink's target.
    final fileSystem = runner.host.fileSystem;
    if (!fileSystem.link(runnerPath).existsSync() &&
        fileSystem.directory(runnerPath).existsSync()) {
      await fileSystem.directory(runnerPath).delete(recursive: true);
    }
    final resourceDir = swiftResourceDir(toolchain.darwinSdkBundle);
    final moduleCache = p.join(buildDir, 'swift-module-cache');
    await runner.host.fileSystem.directory(moduleCache).create(recursive: true);
    final clangBuiltins = _clangBuiltins(resourceDir, runner.host.fileSystem);
    final compilerRt = compilerRtIos(
      toolchain.darwinSdkBundle,
      libraryName: toolchain.target.compilerRtName,
      files: runner.host.fileSystem,
    );
    final macroPlugins = await _macroPlugins?.call(toolchain) ?? const [];

    final swiftc = ProcessInvocation.forHost(toolchain.host, toolchain.swiftc, [
      '-sdk',
      iphoneSdk,
      '-target',
      if (packages == null)
        toolchain.target.targetTriple
      else
        toolchain.target.buildPlatform.buildTriple(packages.deploymentTarget),
      '-resource-dir',
      resourceDir,
      '-F',
      p.dirname(frameworkPath),
      '-framework',
      project.baseName,
      '-parse-as-library',
      '-module-cache-path',
      moduleCache,
      '-use-ld=${toolchain.ld64Lld}',
      '-Xfrontend',
      '-enable-cross-import-overlays',
      '-Xfrontend',
      '-disable-modules-validate-system-headers',
      // The Darwin SDK's SwiftUI declares `@State` and friends as macros
      // implemented by Apple's closed SwiftUIMacros plugin, which neither
      // the SDK bundle nor a non-Xcode toolchain ships. Route those modules
      // to the OpenAppleMacros server, as the SwiftPM builds do.
      ...macroPlugins,
      '-Xcc',
      '-isysroot',
      '-Xcc',
      iphoneSdk,
      if (clangBuiltins != null) ...['-Xcc', '-isystem', '-Xcc', clangBuiltins],
      // swiftc hands the final link off to whatever clang is on the driving
      // host, asking it to invoke ld64.lld. On macOS that clang is Apple's
      // own and already knows how to synthesize "-arch"/"-platform_version"
      // for a Darwin target from -target alone. The Ubuntu-packaged clang
      // CI installs has no such Darwin-target-inference logic (it isn't an
      // Apple clang), so it passes neither flag through and ld64.lld fails
      // with "must specify -platform_version" / "missing or unsupported
      // -arch arm64". ObjcRunnerBuilder never hits this because it invokes
      // ld64.lld directly with both flags explicit; do the same for the
      // Swift link by forcing them through as literal linker arguments,
      // which works identically on every host (confirmed locally: the
      // macOS-clang-driven link produces byte-identical linker invocation
      // whether or not these are passed explicitly, so this is safe there
      // too).
      '-Xlinker',
      '-arch',
      '-Xlinker',
      'arm64',
      '-Xlinker',
      '-platform_version',
      '-Xlinker',
      toolchain.target.linkerPlatform,
      '-Xlinker',
      packages?.deploymentTarget ?? _iosMinimumVersion,
      '-Xlinker',
      toolchain.target.sdkVersion(iphoneSdk) ?? composeDefaultSdkVersion,
      // Same non-Apple-clang gap as above, one layer further in: Apple
      // clang's Darwin driver also auto-links the platform's compiler-rt
      // static archive (libclang_rt.ios.a, which provides
      // __isPlatformVersionAtLeast among other runtime helpers), and the
      // Ubuntu-packaged clang doesn't do that either — confirmed against a
      // real CI run failing with "undefined symbol:
      // ___isPlatformVersionAtLeast" only after the -arch/-platform_version
      // fix above let the link get this far. Pass the same real
      // libclang_rt.ios.a konan_configuration.dart already stages from the
      // Darwin SDK bundle's own Xcode toolchain (see
      // _findCompilerRtDarwinDir there for the exact layout/rationale).
      if (compilerRt != null) ...['-Xlinker', compilerRt],
      '-Xlinker',
      '-dead_strip',
      '-Xlinker',
      '-rpath',
      '-Xlinker',
      '@executable_path/Frameworks',
      // The Swift packages the Xcode project declares: their modules, the
      // module maps of their C targets, binary frameworks, and the
      // aggregate dylib (already named as the embedded framework).
      ...?packages?.swiftcArguments,
      ...project.swiftSources,
      '-o',
      runnerPath,
    ]);
    await _runChecked(
      swiftc.executable,
      swiftc.arguments,
      workingDirectory: project.root,
    );
    MachOValidator(runner.host.fileSystem).validate64BitExecutable(runnerPath);
    runner.makeExecutable(runnerPath);
    return runnerPath;
  }
}

String? _clangBuiltins(String resourceDir, HostFileSystemInterface files) {
  final candidate = p.join(resourceDir, 'clang', 'include');
  if (files.file(p.join(candidate, 'stdarg.h')).existsSync()) return candidate;
  return null;
}

String _iphoneSdk<T extends PlatformHostInterface>(
  ComposeToolchain<T> toolchain,
) {
  // See the matching comment in objc_runner_builder.dart: darwinSdkPath is
  // already the resolved "iPhoneOS(.\d+)?.sdk" leaf.
  if (toolchain.target.host.fileSystem
      .directory(toolchain.darwinSdkPath)
      .existsSync()) {
    return toolchain.darwinSdkPath;
  }
  throw XcrossError(
    '${toolchain.target.buildPlatform.sdkName} SDK not found at ${toolchain.darwinSdkPath}',
  );
}

/// `libclang_rt.ios.a` under
/// `.../XcodeDefault.xctoolchain/usr/lib/clang/<version>/lib/darwin/` in a
/// Darwin SDK artifact bundle, or null when that layout isn't there (e.g.
/// test fixtures, a stripped-down bundle). A non-Apple clang driving the
/// Swift link doesn't auto-link this the way Apple's own clang does; see
/// the call site's comment. Mirrors konan_configuration.dart's
/// _findCompilerRtDarwinDir, duplicated rather than shared for the same
/// reason as _sdkVersion above.
@internal
String? compilerRtIos(
  String darwinSdkBundle, {
  required HostFileSystemInterface files,
  String libraryName = 'libclang_rt.ios.a',
}) {
  final clang = files.directory(
    p.join(
      darwinSdkBundle,
      'Developer',
      'Toolchains',
      'XcodeDefault.xctoolchain',
      'usr',
      'lib',
      'clang',
    ),
  );
  if (!clang.existsSync()) return null;
  // Sorted for determinism, matching konan_configuration.dart's
  // _findCompilerRtDarwinDir and DarwinSdk._firstSdk's sorted-listing
  // convention — see the comment there for why.
  final versions = clang.listSync().whereType<Directory>().toList()
    ..sort((a, b) => b.path.compareTo(a.path));
  for (final entry in versions) {
    final candidate = p.join(entry.path, 'lib', 'darwin', libraryName);
    if (files.file(candidate).existsSync()) return candidate;
  }
  return null;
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
