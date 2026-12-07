// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:darwin_sdk_kit/target/shared/ios_target.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/swiftpm/errors.dart';
import 'package:xcross/src/shared/swiftpm/filesystem.dart';
import 'package:xcross/src/shared/swiftpm/host_build_services.dart';
import 'package:xcross/src/shared/swiftpm/librarian_resolver.dart';
import 'package:xcross/src/shared/swiftpm/macho_dylib_rewriter.dart';
import 'package:xcross/src/shared/swiftpm/sdk_identity.dart';

@internal
final class WindowsSwiftPmHostBuildServices<T extends PlatformHostInterface>
    implements SwiftPmHostBuildServices<T> {
  WindowsSwiftPmHostBuildServices({
    required this.target,
    required this.filesystem,
    required this.sdkIdentity,
    required this.runner,
    required this.sdkRepository,
    required this.toolchainResolver,
    required this.librarianResolver,
  }) {
    if (!identical(target.host, filesystem.host) ||
        !identical(target.host, runner.host) ||
        !identical(runner, toolchainResolver.runner) ||
        !identical(runner.host, sdkRepository.host) ||
        !identical(runner, librarianResolver.runner) ||
        !identical(filesystem, librarianResolver.filesystem)) {
      throw ArgumentError(
        'SwiftPM host services must share the configured target, runner and filesystem',
      );
    }
  }
  @override
  final IosTarget<T> target;
  @override
  final SwiftPmFilesystem<T> filesystem;
  @override
  final SwiftPmSdkIdentity sdkIdentity;
  final ProcessRunner<T> runner;
  final DarwinSdkRepository<T> sdkRepository;
  final DarwinToolchainResolver<T> toolchainResolver;
  final SwiftPmLibrarianResolver<T> librarianResolver;
  @override
  Future<void> stageBinaryFramework(
    String source,
    String destination, {
    bool? copy,
  }) =>
      filesystem.stageBinaryFramework(source, destination, copy: copy ?? true);
  @override
  Future<String?> cCompiler(String sysroot) =>
      toolchainResolver.resolveDarwinClang(sysroot);
  @override
  Future<String?> cxxCompiler(String sysroot) =>
      toolchainResolver.resolveDarwinClang(sysroot, name: 'clang++');
  @override
  Future<void> configureToolset(
    Map<String, Object> toolset,
    String linker,
    String? cc,
    String? cxx,
  ) async {
    for (final entry in {
      'cCompiler': ('clang', cc),
      'cxxCompiler': ('clang++', cxx),
    }.entries) {
      final path =
          entry.value.$2 ?? await librarianResolver.resolveTool(entry.value.$1);
      if (path == null) throw StateError('Could not find ${entry.value.$1}.');
      toolset[entry.key] = {
        'path': path.replaceAll(r'\', '/'),
        'extraCLIOptions': [r'-fdebug-prefix-map=C:\=/'],
      };
    }
    toolset['linker'] = {
      'path': filesystem.artifactFileSystem
          .file(linker)
          .resolveSymbolicLinksSync()
          .replaceAll(r'\', '/'),
    };
  }

  @override
  Future<Map<String, Object>> buildToolchainIdentity(DarwinSdk? sdk) async {
    if (sdk == null) {
      throw SwiftPmError(
        'Darwin Swift SDK not found. Run `xcross sdk install <Xcode.xip>` first.',
      );
    }
    final sysroot = sdkRepository.iosSdk(sdk, target: target.buildPlatform);
    final identity = await sdkIdentity.swiftPmBuildToolchainIdentity(
      cCompilerPath: await toolchainResolver.resolveDarwinClang(sysroot),
      cxxCompilerPath: await toolchainResolver.resolveDarwinClang(
        sysroot,
        name: 'clang++',
      ),
      linkerPath: await toolchainResolver.resolveLd64Lld(),
      librarianPath: await librarianResolver.resolveLibrarian(),
    );
    return identity;
  }

  @override
  Future<void> rewriteDylib(String path, Set<String> names) async {
    final file = filesystem.artifactFileSystem.file(path);
    final bytes = await file.readAsBytes();
    if (MachODylibRewriter.rewriteBytes(
      bytes,
      dylibName: p.basename(path),
      producedDylibNames: names,
      source: path,
    )) {
      await file.writeAsBytes(bytes, flush: true);
    }
  }
}
