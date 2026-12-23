// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/host/shared/flutter/native_host_tools.dart';
import 'package:xcross/src/host/windows/flutter/windows_toolchain_plugin_layout.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/swiftpm/apple_host_tools.dart';
import 'package:xcross/src/shared/swiftpm/open_apple_macros.dart';

@internal
final class WindowsNativeHostTools<T extends WindowsHostInterface>
    implements NativeHostTools<T>, NativeAssetLaunchDiagnostics {
  WindowsNativeHostTools(this.host, this.runner) {
    if (!identical(host, runner.host)) {
      throw ArgumentError('Native host tools and runner must share one host');
    }
  }
  @override
  final T host;
  final ProcessRunner<T> runner;
  @override
  String get artifactPlatform {
    if (!const ['arm64', 'x64'].contains(host.architecture)) {
      throw FlutterBuildError(
        'Unsupported Flutter host architecture: ${host.architecture}',
      );
    }
    return 'windows-${host.architecture}';
  }

  @override
  String engineCacheDirectory({String? sdkDart}) {
    if (sdkDart == null) return artifactPlatform;

    // DartNative 1.16 installs x64 Dart even on Windows ARM64. Inspect the
    // SDK executable, not the set of directories left by past precaches.
    return _dartPlatform(host.fileSystem.file(sdkDart)) ?? artifactPlatform;
  }

  @override
  bool get flutterManagesIosEngineArtifacts => false;
  @override
  ToolchainPluginLayoutInterface get toolchainPluginLayout =>
      const WindowsToolchainPluginLayout();
  @override
  Future<HostCompiler> compiler(String clang) async =>
      (executable: clang, arguments: const <String>[]);
  @override
  Future<String> forwarder(String executable, String? launcher) async {
    if (_native(executable)) return executable;
    if (launcher != null &&
        _native(launcher) &&
        host.fileSystem.file(launcher).existsSync()) {
      return launcher;
    }
    final resolved = await runner.which('xcross.exe');
    if (resolved == null) throw missingNativeAssetToolForwarderError();
    return resolved;
  }

  @override
  NativeAssetLaunchDiagnostic? nativeAssetLaunchDiagnostic(
    String workspaceRoot,
  ) {
    final firstSpace = workspaceRoot.indexOf(' ');
    if (firstSpace <= 0) return null;
    final truncatedPath = workspaceRoot.substring(0, firstSpace);
    return NativeAssetLaunchDiagnostic(
      outputFragment:
          "'$truncatedPath' is not recognized as an internal or external command",
      hint:
          'Flutter could not launch Dart for a native asset hook because the '
          'xcross cache path contains a space. Use Flutter 3.50.0 or later '
          'and point xcross to that SDK (for example via roots.flutterSdk in '
          'the xcross config), then retry. You do not need to move the cache.',
    );
  }

  @override
  Future<void> link(String path, String target) async {
    final directory = host.fileSystem.directory(target).existsSync();
    final result = await runner.run(await runner.locateTool('cmd'), [
      '/c',
      'mklink',
      if (directory) '/J' else '/H',
      host.paths.ioPath(path),
      host.paths.ioPath(target),
    ]);
    if (result.exitCode == 0) return;
    if (!directory) {
      final source = host.fileSystem.file(target);
      final copy = await source.copy(host.paths.ioPath(path));
      copy.setLastModifiedSync(source.lastModifiedSync());
      return;
    }
    throw FileSystemException(result.stderr.trim(), path);
  }

  bool _native(String path) =>
      p.windows.basename(path).toLowerCase() == 'xcross.exe';
}

String? _dartPlatform(File executable) {
  try {
    final file = executable.openSync();
    try {
      return switch (_readPeMachine(file)) {
        0x8664 => 'windows-x64',
        0xaa64 => 'windows-arm64',
        _ => null,
      };
    } finally {
      file.closeSync();
    }
  } on FileSystemException {
    return null;
  }
}

int? _readPeMachine(RandomAccessFile file) {
  const dosHeaderSize = 64;
  const mzSignature = 0x5a4d;
  final dos = ByteData.sublistView(file.readSync(dosHeaderSize));
  if (dos.lengthInBytes < dosHeaderSize ||
      dos.getUint16(0, Endian.little) != mzSignature) {
    return null;
  }

  // The DOS header's e_lfanew field points to the PE header.
  final peOffset = dos.getUint32(0x3c, Endian.little);
  file.setPositionSync(peOffset);

  const peSignature = 0x00004550; // PE\0\0
  const prefixSize = 6; // Four-byte signature followed by the COFF Machine.
  final pe = ByteData.sublistView(file.readSync(prefixSize));
  if (pe.lengthInBytes < prefixSize ||
      pe.getUint32(0, Endian.little) != peSignature) {
    return null;
  }
  return pe.getUint16(4, Endian.little);
}

@internal
FlutterBuildError missingNativeAssetToolForwarderError() => FlutterBuildError(
  "Windows native assets need the native xcross.exe binary: Flutter's "
  'native_toolchain_c only accepts a C compiler named clang.exe, so xcross '
  'installs copies of xcross.exe as clang.exe/cc.exe/ar.exe/ld.exe tool '
  'aliases. No xcross.exe was found (this happens when xcross runs through '
  '`dart run` or a `dart pub global` .bat launcher). Install the xcross '
  'release binary, add its directory to PATH, or set the xcross launcher path '
  'in `xcross config`.',
);
