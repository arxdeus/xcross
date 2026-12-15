// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:typed_data';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/apple/mach_o_linkedit_aligner.dart';

/// Pure utility helpers shared across Apple native target compilation.
@internal
abstract final class AppleNativeHelpers {
  static final RegExp _entryPointPattern = RegExp(
    r'(?:^|\s)@(?:main|UIApplicationMain)\b|\bNSExtensionMain\b|\bint\s+main\s*\(',
    multiLine: true,
  );

  /// The language modes `swiftc -swift-version` accepts.
  static const swiftLanguageModes = {'4', '4.2', '5', '6'};

  static final RegExp _swiftRelease = RegExp(r'^(\d+)(?:\.\d+)+$');

  /// Maps a `SWIFT_VERSION` to the language mode `swiftc` builds it in, as
  /// Xcode does: a mode stays, any other release (`5.0`, a podspec's `5.9`)
  /// is its major.
  static String? normalizeSwiftVersion(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (swiftLanguageModes.contains(trimmed)) return trimmed;
    return _swiftRelease.firstMatch(trimmed)?[1] ?? trimmed;
  }

  /// Returns whether source files define their own entry point (`main.swift`,
  /// `@main`, `@UIApplicationMain`, `NSExtensionMain`, or C `main`).
  static bool hasExplicitEntryPoint({
    required List<String> swiftFiles,
    required List<String> cStyleFiles,
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
  }) {
    for (final swiftFile in swiftFiles) {
      if (paths.basename(swiftFile) == 'main.swift') return true;
      final file = fileSystem.file(swiftFile);
      if (file.existsSync() &&
          _entryPointPattern.hasMatch(file.readAsStringSync())) {
        return true;
      }
    }
    for (final nativeFile in cStyleFiles) {
      final file = fileSystem.file(nativeFile);
      if (file.existsSync() &&
          _entryPointPattern.hasMatch(file.readAsStringSync())) {
        return true;
      }
    }
    return false;
  }

  /// Ensures thin 64-bit Mach-O files at [binaryPath] have an 8-byte aligned
  /// `LC_SYMTAB.stroff` so modern iOS dyld accepts binaries linked off-macOS.
  static Future<void> alignMachOFile(
    String binaryPath, {
    required HostFileSystemInterface fileSystem,
    required Log log,
  }) async {
    final file = fileSystem.file(binaryPath);
    if (!file.existsSync()) return;
    var bytes = await file.readAsBytes();
    if (!_isThinMachO64(bytes)) return;
    var changed = MachOLinkeditAligner.alignBytes(bytes, source: binaryPath);
    if (!changed &&
        MachOLinkeditAligner.isMisaligned(bytes, source: binaryPath)) {
      final relocated = MachOLinkeditAligner.relocateBytes(
        bytes,
        source: binaryPath,
      );
      if (relocated != null) {
        bytes = relocated;
        changed = true;
      }
    }
    if (changed) {
      await file.writeAsBytes(bytes, flush: true);
      log.logTrace('Realigned LINKEDIT string table in $binaryPath');
    }
  }

  static bool _isThinMachO64(Uint8List bytes) =>
      bytes.length >= 4 &&
      ByteData.sublistView(bytes).getUint32(0, Endian.little) ==
          MachOConstants.magic64;
}
