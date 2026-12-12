// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/errors/errors.dart';

/// Validates that an assembled Apple binary on disk has a complete 64-bit
/// Mach-O header (little- or big-endian magic).
@internal
final class MachOValidator {
  const MachOValidator(this.files, {this.label = 'Runner'});

  final HostFileSystemInterface files;
  final String label;

  static const _littleEndian64Magic = [0xcf, 0xfa, 0xed, 0xfe];
  static const _bigEndian64Magic = [0xfe, 0xed, 0xfa, 0xcf];

  void validate64BitExecutable(String path) {
    final file = files.file(path);
    if (!file.existsSync() || file.lengthSync() < MachOConstants.headerSize64) {
      throw XcrossError('$label Mach-O output is incomplete or missing: $path');
    }
    final handle = file.openSync()..setPositionSync(0);
    try {
      final header = handle.readSync(MachOConstants.headerSize64);
      final magic = header.take(4).toList(growable: false);
      if (!_matchesMagic(magic, _littleEndian64Magic) &&
          !_matchesMagic(magic, _bigEndian64Magic)) {
        throw XcrossError(
          '$label output is not a complete 64-bit Mach-O: $path',
        );
      }
    } finally {
      handle.closeSync();
    }
  }

  static bool _matchesMagic(List<int> actual, List<int> expected) {
    for (var i = 0; i < expected.length; i++) {
      if (actual[i] != expected[i]) return false;
    }
    return true;
  }
}
