// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/shared/signing/adhoc_signer.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/entitlements/entitlements_resolver.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/apple/mach_o_code_signature.dart';
import 'package:xcross/src/shared/apple/mach_o_linkedit_aligner.dart';
import 'package:xcross/src/shared/errors/errors.dart';

/// Refreshes the ad-hoc page hashes of every thin Mach-O binary inside an
/// assembled Apple bundle, first repairing misaligned `LC_SYMTAB` string
/// tables.
@internal
final class AdHocSignatureRefresher {
  const AdHocSignatureRefresher(this.fileSystem, this.paths, {this.invalid});

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final InvalidMachO? invalid;

  /// Refreshes the ad-hoc page hashes of every thin Mach-O in [bundleDir],
  /// first re-aligning a misaligned `LC_SYMTAB` string table, which iOS 27's
  /// dyld refuses to load (see [MachOLinkeditAligner]). A library whose table
  /// has no room to move in place is relocated and signed ad hoc again.
  /// Returns the rewritten binaries.
  Future<List<String>> refresh(
    String bundleDir, {
    void Function(String message)? warn,
  }) async {
    final refreshed = <String>[];
    final bundleDirectory = fileSystem.directory(bundleDir);
    final entities = bundleDirectory
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()
        .toList();
    for (final entity in entities) {
      if (!await _isThinMachO(entity)) continue;
      final relative = paths.relative(entity.path, from: bundleDirectory.path);
      var bytes = await entity.readAsBytes();
      // Before hashing: moving the string table changes the hashed pages.
      var changed = MachOLinkeditAligner.alignBytes(
        bytes,
        source: entity.path,
        invalid: invalid,
      );
      if (!changed &&
          MachOLinkeditAligner.isMisaligned(
            bytes,
            source: entity.path,
            invalid: invalid,
          )) {
        final resigned = _relocate(entity, bytes);
        if (resigned != null) {
          bytes = resigned;
          changed = true;
        } else {
          warn?.call(
            '$relative has a misaligned LINKEDIT string table that cannot be '
            'moved without relinking, and iOS 27 refuses to load it. Strip it '
            'with LLVM 23 or newer, or link it with Apple ld64.',
          );
        }
      }
      changed |= MachOCodeSignature.refreshAdHocPageHashes(
        bytes,
        invalid: (message) => _failInvalid(entity.path, message),
      );
      if (!changed) continue;
      await entity.writeAsBytes(bytes, flush: true);
      refreshed.add(relative);
    }
    return refreshed;
  }

  /// Relocates the string table of a library and signs it ad hoc again, or
  /// returns null. Executables keep their signature: it may carry
  /// entitlements this refresher does not know.
  Uint8List? _relocate(File entity, Uint8List bytes) {
    final fileType = ByteData.sublistView(bytes).getUint32(12, Endian.little);
    if (fileType == _mhExecute) return null;
    final relocated = MachOLinkeditAligner.relocateBytes(
      bytes,
      source: entity.path,
      invalid: invalid,
    );
    if (relocated == null) return null;
    try {
      return AdHocSigner.sign(
        relocated,
        path: entity.path,
        identifier: _identifier(entity.path),
        entitlements: const {},
      );
    } on AppleError {
      return null;
    }
  }

  /// The enclosing bundle's `CFBundleIdentifier`, else the binary's name.
  String _identifier(String binary) {
    final info = fileSystem.file(
      paths.join(paths.dirname(binary), 'Info.plist'),
    );
    try {
      if (info.existsSync()) {
        final plist = EntitlementsResolver.parsePlist(info.readAsBytesSync());
        if (plist case {
          'CFBundleIdentifier': final String id,
        } when id.isNotEmpty) {
          return id;
        }
      }
    } on Object {
      // Fall back to the name below.
    }
    return paths.basenameWithoutExtension(binary);
  }

  Never _failInvalid(String binaryPath, String message) {
    final full = '$binaryPath: invalid Mach-O: $message';
    final callback = invalid;
    if (callback != null) callback(full);
    throw XcrossError(full);
  }

  static const _mhExecute = 0x2;

  static Future<bool> _isThinMachO(File file) async {
    if (await file.length() < MachOConstants.headerSize64) return false;
    final header = await file.openRead(0, 4).expand((chunk) => chunk).toList();
    return ByteData.sublistView(
          Uint8List.fromList(header),
        ).getUint32(0, Endian.little) ==
        MachOConstants.magic64;
  }
}
