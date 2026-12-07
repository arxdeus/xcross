// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/host/shared/swiftpm/apple_tool_shim_templates_posix.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shim_renderer.dart';
import 'package:xcross/src/shared/swiftpm/apple_tool_shims.dart';
import 'package:xcross/src/shared/tool/tool_alias_operation.dart';

@internal
final class PosixAppleToolShimRenderer<T extends PlatformHostInterface>
    implements AppleToolShimRenderer<T> {
  PosixAppleToolShimRenderer(this.host);
  @override
  final T host;
  @override
  Future<void> install(
    String directory,
    AppleToolShimConfig config, {

    String? toolForwarderExecutable,
  }) async {
    final otoolShim = host.paths.context.join(directory, 'otool');
    final auxiliaryTools = <String, String>{
      'lipo': config.lipo,
      if (config.otool != null) 'otool': otoolShim,
      'install_name_tool': ?config.installNameTool,
      'strip': ?config.strip,
    };
    await host.fileSystem.directory(directory).create(recursive: true);

    if (config.otool case final otool?) {
      await _writeUnixShim(
        directory,
        'otool',
        renderUnixOtoolShim(
          tool: otool.executable,
          usesObjdump: otool.usesObjdump,
        ),
      );
    }
    final compilerScript = renderUnixCompilerShim(
      iosSdk: config.iosSdk,
      clang: config.clang,
      hostCompiler: config.hostCompiler,
      hostCompilerArguments: config.hostCompilerArguments,
      linker: config.linker,
      deploymentTarget: config.deploymentTarget,
      target: config.target,
    );
    await _writeUnixShim(directory, 'clang', compilerScript);
    await _writeUnixShim(directory, 'cc', compilerScript);
    await _writeUnixShim(directory, 'ar', renderUnixToolShim(config.archiver));
    // native_toolchain_c resolves the Apple linker as `ld` beside clang; keep
    // it on the selected Mach-O linker, but let host GCC link through the
    // host ld (see renderUnixLinkerShim).
    await _writeUnixShim(directory, 'ld', renderUnixLinkerShim(config.linker));
    final placeholderSdks = host.paths.context.join(
      directory,
      'placeholder-sdks',
    );
    final xcrunShim = renderUnixXcrunShim(
      config.xcrun,
      targetSdk: config.target.sdkName,
      placeholderSdks: placeholderSdks,
    );
    for (final sdk in xcrunShim.placeholders) {
      await host.fileSystem
          .directory(host.paths.context.join(placeholderSdks, '$sdk.sdk'))
          .create(recursive: true);
    }
    await _writeUnixShim(directory, 'xcrun', xcrunShim.script);
    if (toolForwarderExecutable != null) {
      await _writeUnixShim(
        directory,
        'plutil',
        renderUnixToolShim(
          toolForwarderExecutable,
          leadingArguments: const [ToolAliasOperation.plutilAliasMarker],
        ),
      );
    }

    for (final tool in auxiliaryTools.entries) {
      if (tool.key != 'otool') {
        await _writeUnixShim(
          directory,
          tool.key,
          renderUnixToolShim(tool.value),
        );
      }
    }
    await _writeUnixShim(directory, 'codesign', unixCodesignShim);
  }

  Future<void> _writeUnixShim(
    String directory,
    String name,
    String contents,
  ) async {
    final file = host.fileSystem.file(host.paths.context.join(directory, name));
    await file.writeAsString(contents);
    host.fileSystem.makeExecutable(file.path);
  }
}
