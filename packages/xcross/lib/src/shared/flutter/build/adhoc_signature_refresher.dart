import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/apple/mach_o_code_signature.dart';
import 'package:xcross/src/shared/apple/mach_o_string_table_alignment.dart';
import 'package:xcross/src/shared/flutter/errors.dart';

@internal
final class AdHocSignatureRefresher {
  const AdHocSignatureRefresher(this.fileSystem, this.paths);

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  /// Refreshes the ad-hoc page hashes of every thin Mach-O in [bundleDir],
  /// first re-aligning a misaligned `LC_SYMTAB` string pool (see
  /// [MachOStringTableAlignment]). Returns the rewritten binaries.
  Future<List<String>> refresh(
    String bundleDir, {
    void Function(String message)? warn,
  }) async {
    final refreshed = <String>[];
    final entities = fileSystem
        .directory(bundleDir)
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()
        .toList();
    for (final entity in entities) {
      if (!await _isThinMachO(entity)) continue;
      final bytes = await entity.readAsBytes();
      Never invalid(String message) =>
          throw FlutterBuildError('${entity.path}: invalid Mach-O: $message');
      // Before hashing: moving the string pool changes the hashed pages.
      final aligned = MachOStringTableAlignment.align(bytes, invalid: invalid);
      if (!aligned &&
          MachOStringTableAlignment.isMisaligned(bytes, invalid: invalid)) {
        warn?.call(
          '${paths.relative(entity.path, from: bundleDir)} has a misaligned '
          'LINKEDIT string pool with no room to fix it in place; iOS 27 '
          'refuses to load it. Relink it, or strip it with LLVM 23 or newer.',
        );
      }
      final rehashed = MachOCodeSignature.refreshAdHocPageHashes(
        bytes,
        invalid: invalid,
      );
      if (!aligned && !rehashed) continue;
      await entity.writeAsBytes(bytes, flush: true);
      refreshed.add(paths.relative(entity.path, from: bundleDir));
    }
    return refreshed;
  }

  static Future<bool> _isThinMachO(File file) async {
    if (await file.length() < MachOConstants.headerSize64) return false;
    final header = await file.openRead(0, 4).expand((chunk) => chunk).toList();
    return ByteData.sublistView(
          Uint8List.fromList(header),
        ).getUint32(0, Endian.little) ==
        MachOConstants.magic64;
  }
}
