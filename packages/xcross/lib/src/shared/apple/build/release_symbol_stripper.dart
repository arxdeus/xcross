// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/build/apple_debug_symbols.dart';
import 'package:xcross/src/shared/apple/build/apple_native_helpers.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';

/// Removes the debug map from the binaries of a Release bundle, as Xcode does
/// for an archive, after saving each one's dSYM beside the app. Also removes
/// runtime search paths into the build machine's Swift toolchain.
///
/// The debug map lists the absolute path of every object file and source
/// directory on the build machine. A binary without one is left untouched, so
/// prebuilt vendor frameworks keep their bytes.
@internal
final class ReleaseSymbolStripper<T extends PlatformHostInterface> {
  ReleaseSymbolStripper({
    required this.runner,
    required DarwinToolchainResolver<T> toolchain,
    Future<bool> Function(String binary, String dsym)? extractSymbols,
    Future<String?> Function()? locateStrip,
  }) : _extractSymbols =
           extractSymbols ??
           AppleDebugSymbols(runner: runner, toolchain: toolchain).extract,
       _locateStrip =
           locateStrip ?? (() => toolchain.locateLlvmTool('llvm-strip'));

  final ProcessRunner<T> runner;
  final Future<bool> Function(String binary, String dsym) _extractSymbols;
  final Future<String?> Function() _locateStrip;

  static const _objectFileStab = 0x66;
  static const _lcRpath = 0x8000001c;

  /// Strips the binaries under [stagingPath]; dSYMs go beside [appPath].
  /// Returns the names of the dSYMs written.
  Future<Set<String>> strip(
    String stagingPath, {
    required String appPath,
  }) async {
    final files = runner.host.fileSystem;
    final paths = runner.host.paths.context;
    final binaries = <String>[];
    for (final entity
        in files
            .directory(stagingPath)
            .listSync(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final bytes = entity.readAsBytesSync();
      if (removeRpaths(bytes, _isBuildMachineDirectory)) {
        await entity.writeAsBytes(bytes, flush: true);
      }
      if (hasDebugMap(bytes)) binaries.add(entity.path);
    }
    binaries.sort();
    final written = <String>{};
    if (binaries.isEmpty) return written;
    final tool = await _locateStrip();
    for (final binary in binaries) {
      final parent = paths.dirname(binary);
      final name = paths.equals(parent, stagingPath)
          ? paths.basename(appPath)
          : const {'.framework', '.appex'}.contains(paths.extension(parent))
          ? paths.basename(parent)
          : paths.basename(binary);
      final dsym = paths.join(paths.dirname(appPath), '$name.dSYM');
      if (await _extractSymbols(binary, dsym)) written.add('$name.dSYM');
      if (tool == null) continue;
      await runner.runChecked(tool, [
        '-S',
        binary,
        '-o',
        binary,
      ], label: 'llvm-strip');
      // Before LLVM 23, llvm-strip can leave a string table iOS 27 refuses to
      // load.
      await AppleNativeHelpers.alignMachOFile(
        binary,
        fileSystem: files,
        log: runner.log,
      );
    }
    if (tool == null) {
      runner.log.logWarn(
        'llvm-strip not found; the Release app keeps build machine paths in '
        'its debug map. Install LLVM to remove them.',
      );
    }
    return written;
  }

  bool _isBuildMachineDirectory(String rpath) => isToolchainRpath(
    rpath,
    exists: (path) => runner.host.fileSystem.directory(path).existsSync(),
  );

  static final _toolchainRpath = RegExp(
    r'^(.+[/\\]lib)[/\\]swift(?:-[\d.]+)?[/\\][^/\\]+$',
  );

  /// Whether [rpath] names the Swift runtime of this machine's toolchain.
  ///
  /// Off macOS, swift-driver adds `<toolchain>/usr/lib/swift-6.2/iphoneos`,
  /// which that toolchain does not even have, so its `lib` is looked for.
  /// Every other path stays, as in Xcode: it may name a directory of the
  /// device, or one inside Xcode in a prebuilt framework.
  @visibleForTesting
  static bool isToolchainRpath(
    String rpath, {
    required bool Function(String path) exists,
  }) {
    if (rpath.startsWith('@') || rpath.startsWith('/Applications/')) {
      return false;
    }
    final library = _toolchainRpath.firstMatch(rpath)?.group(1);
    return library != null && exists(library);
  }

  /// Removes the runtime search paths [remove] accepts from the Mach-O
  /// [bytes], in place. Returns whether any was removed.
  @visibleForTesting
  static bool removeRpaths(Uint8List bytes, bool Function(String) remove) {
    if (!_isMachO64(bytes)) return false;
    try {
      final file = MachOFile.parse(
        bytes,
        invalid: (message) => throw FormatException(message),
      );
      final kept = BytesBuilder(copy: false);
      var count = 0;
      for (final command in file.commands) {
        final end = command.offset + command.size;
        if (command.type == _lcRpath && command.size > 12) {
          final path = file.nullTerminatedString(
            command.offset +
                file.data.getUint32(command.offset + 8, Endian.little),
            end,
            'rpath is not null-terminated',
          );
          if (remove(path)) continue;
        }
        kept.add(Uint8List.sublistView(bytes, command.offset, end));
        count++;
      }
      if (count == file.commands.length) return false;
      final commands = Uint8List.fromList(kept.takeBytes());
      const start = MachOConstants.headerSize64;
      final oldEnd = start + file.data.getUint32(20, Endian.little);
      bytes
        ..fillRange(start, oldEnd, 0)
        ..setAll(start, commands);
      file.data
        ..setUint32(16, count, Endian.little)
        ..setUint32(20, commands.length, Endian.little);
      return true;
    } on FormatException {
      return false;
    }
  }

  static bool _isMachO64(Uint8List bytes) =>
      bytes.length >= MachOConstants.headerSize64 &&
      ByteData.sublistView(bytes).getUint32(0, Endian.little) ==
          MachOConstants.magic64;

  /// Whether the Mach-O [bytes] name the object files they were linked from.
  @visibleForTesting
  static bool hasDebugMap(Uint8List bytes) {
    if (!_isMachO64(bytes)) return false;
    try {
      final file = MachOFile.parse(
        bytes,
        invalid: (message) => throw FormatException(message),
      );
      for (final command in file.commands) {
        if (command.type != MachOConstants.lcSymtab) continue;
        final table = file.parseSymbolTable(command);
        for (var i = 0; i < table.symbolCount; i++) {
          if (bytes[table.symbolOffset + i * 16 + 4] == _objectFileStab) {
            return true;
          }
        }
      }
    } on FormatException {
      return false;
    }
    return false;
  }
}
