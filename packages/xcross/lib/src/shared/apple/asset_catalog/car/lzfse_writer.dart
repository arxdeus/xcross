// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/lzfse_v2.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/lzvn_encoder.dart';

/// Writes LZFSE streams byte for byte like Apple's encoder, which `actool`
/// uses for CoreUI renditions.
@internal
abstract final class LzfseWriter {
  static const _lzvnThreshold = 4096;
  static const _minCompressible = 8;

  /// [data] as an LZFSE stream: `bvx2`, `bvxn` or `bvx-` blocks followed by
  /// `bvx$`.
  static Uint8List compress(Uint8List data) {
    if (data.length >= _lzvnThreshold) return LzfseV2Encoder(data).encode();
    if (data.length >= _minCompressible) {
      final payload = lzvn(data);
      if (payload.length < data.length) {
        return _block('bvxn', [data.length, payload.length], payload);
      }
    }
    return _block('bvx-', [data.length], data);
  }

  /// [data] as a raw LZVN opcode stream, terminated by the end-of-stream
  /// opcode.
  static Uint8List lzvn(Uint8List data) => LzvnEncoder(data).encode();

  static Uint8List _block(String magic, List<int> sizes, Uint8List payload) {
    final header = ByteData(sizes.length * 4);
    for (final (i, size) in sizes.indexed) {
      header.setUint32(i * 4, size, Endian.little);
    }
    return (BytesBuilder(copy: false)
          ..add(magic.codeUnits)
          ..add(header.buffer.asUint8List())
          ..add(payload)
          ..add(r'bvx$'.codeUnits))
        .toBytes();
  }
}
