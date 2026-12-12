// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/shared/signing/adhoc_signer.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/entitlements/entitlements_resolver.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/apple/mach_o_code_signature.dart';
import 'package:xcross/src/shared/apple/mach_o_linkedit_aligner.dart';
import 'package:xcross/src/shared/errors/errors.dart';

/// Cross-platform pure-Dart ad-hoc bundle signer for Apple `.app` bundles.
///
/// Signs embedded `Frameworks/`, `PlugIns/*.appex`, and the top-level
/// application executable bottom-up using [AdHocSigner], avoiding any
/// dependency on macOS `/usr/bin/codesign`.
@internal
final class AdHocBundleSigner {
  const AdHocBundleSigner({
    required this.fileSystem,
    required this.paths,
    required this.log,
  });

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final Log log;

  /// Signs [appPath] bottom-up (`Frameworks/`, `PlugIns/*.appex`, then main
  /// bundle), optionally aligning thin arm64 `LC_SYMTAB` string tables first.
  Future<void> signAppBundle(
    String appPath, {
    required String fallbackBundleId,
    bool alignLinkedit = true,
  }) async {
    await _signFrameworksDir(
      paths.join(appPath, 'Frameworks'),
      parentBundleId: fallbackBundleId,
      alignLinkedit: alignLinkedit,
    );

    final pluginsPath = paths.join(appPath, 'PlugIns');
    final pluginsDir = fileSystem.directory(pluginsPath);
    if (pluginsDir.existsSync()) {
      final entries = pluginsDir.listSync(followLinks: false).toList()
        ..sort(
          (a, b) => paths.basename(a.path).compareTo(paths.basename(b.path)),
        );
      for (final entry in entries) {
        final name = paths.basename(entry.path);
        if (entry is Directory && name.endsWith('.appex')) {
          final appexPath = paths.join(pluginsPath, name);
          final extName = paths.basenameWithoutExtension(name);
          await _signFrameworksDir(
            paths.join(appexPath, 'Frameworks'),
            parentBundleId: '$fallbackBundleId.$extName',
            alignLinkedit: alignLinkedit,
          );
          await _signBundle(
            appexPath,
            fallbackIdentifier: '$fallbackBundleId.$extName',
            requiredBinary: true,
            alignLinkedit: alignLinkedit,
          );
        }
      }
    }

    await _signBundle(
      appPath,
      fallbackIdentifier: fallbackBundleId,
      requiredBinary: true,
      alignLinkedit: alignLinkedit,
    );
  }

  Future<void> _signFrameworksDir(
    String frameworksPath, {
    required String parentBundleId,
    required bool alignLinkedit,
  }) async {
    final dir = fileSystem.directory(frameworksPath);
    if (!dir.existsSync()) return;

    final entries = dir.listSync(followLinks: false).toList()
      ..sort(
        (a, b) => paths.basename(a.path).compareTo(paths.basename(b.path)),
      );
    for (final entry in entries) {
      final name = paths.basename(entry.path);
      final entryPath = paths.join(frameworksPath, name);
      if (entry is Directory && name.endsWith('.framework')) {
        final fwName = paths.basenameWithoutExtension(name);
        await _signBundle(
          entryPath,
          fallbackIdentifier: '$parentBundleId.framework.$fwName',
          requiredBinary: false,
          alignLinkedit: alignLinkedit,
        );
      } else if (entry is File && name.endsWith('.dylib')) {
        await _signMachOFile(
          entryPath,
          identifier: name,
          infoPlist: null,
          alignLinkedit: alignLinkedit,
        );
      }
    }
  }

  Future<void> _signBundle(
    String bundlePath, {
    required String fallbackIdentifier,
    required bool requiredBinary,
    required bool alignLinkedit,
  }) async {
    final infoPlistFile = fileSystem.file(paths.join(bundlePath, 'Info.plist'));
    Uint8List? infoPlistBytes;
    var executableName = paths.basenameWithoutExtension(bundlePath);
    var identifier = fallbackIdentifier;

    if (infoPlistFile.existsSync()) {
      infoPlistBytes = await infoPlistFile.readAsBytes();
      Object? parsed;
      try {
        parsed = EntitlementsResolver.parsePlist(infoPlistBytes);
      } on Object {
        parsed = null;
      }
      if (parsed is Map) {
        final exec = parsed['CFBundleExecutable'];
        if (exec is String && exec.isNotEmpty) {
          executableName = exec;
        }
        final id = parsed['CFBundleIdentifier'];
        if (id is String && id.isNotEmpty) {
          identifier = id;
        }
      }
    }

    final binaryPath = paths.join(bundlePath, executableName);
    if (!fileSystem.file(binaryPath).existsSync()) {
      if (requiredBinary) {
        throw XcrossError(
          'Expected bundle executable at $binaryPath for ad-hoc signing.',
        );
      }
      return;
    }

    await _signMachOFile(
      binaryPath,
      identifier: identifier,
      infoPlist: infoPlistBytes,
      alignLinkedit: alignLinkedit,
    );
  }

  Future<void> _signMachOFile(
    String binaryPath, {
    required String identifier,
    required Uint8List? infoPlist,
    required bool alignLinkedit,
  }) async {
    final file = fileSystem.file(binaryPath);
    final bytes = await file.readAsBytes();
    if (!_isThinArm64MachO(bytes)) {
      log.logTrace(
        'Skipping ad-hoc signing for non-Mach-O or universal binary: $binaryPath',
      );
      return;
    }

    var aligned = false;
    try {
      if (alignLinkedit) {
        aligned = MachOLinkeditAligner.alignBytes(bytes, source: binaryPath);
      }
      final signed = AdHocSigner.sign(
        bytes,
        path: binaryPath,
        identifier: identifier,
        entitlements: const {},
        infoPlist: infoPlist,
      );
      await file.writeAsBytes(signed, flush: true);
      fileSystem.makeExecutable(binaryPath);
    } on AppleError catch (error) {
      if (aligned) {
        MachOCodeSignature.refreshAdHocPageHashes(
          bytes,
          invalid: (message) =>
              throw XcrossError('$binaryPath: invalid Mach-O: $message'),
        );
        await file.writeAsBytes(bytes, flush: true);
        fileSystem.makeExecutable(binaryPath);
      }
      log.logWarn('Skipping ad-hoc signing for $binaryPath: ${error.message}');
    }
  }

  static bool _isThinArm64MachO(Uint8List bytes) {
    if (bytes.length < MachOConstants.headerSize64) return false;
    final data = ByteData.sublistView(bytes);
    return data.getUint32(0, Endian.little) == MachOConstants.magic64 &&
        data.getUint32(4, Endian.little) == MachOConstants.cpuTypeArm64;
  }
}
