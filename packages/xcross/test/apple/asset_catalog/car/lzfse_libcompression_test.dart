// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

// Verifies LzfseWriter against Apple's real LZFSE decoder.
// ignore_for_file: avoid_private_typedef_functions
@TestOn('mac-os')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/lzfse_writer.dart';

typedef _DecodeC =
    Size Function(
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Pointer<Void>,
      Int32,
    );
typedef _Decode =
    int Function(Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Void>, int);

/// Decodes [stream] with Apple's libcompression (COMPRESSION_LZFSE = 0x801).
Uint8List _appleDecode(Uint8List stream, int expected) {
  final lib = DynamicLibrary.open('/usr/lib/libcompression.dylib');
  final decode = lib.lookupFunction<_DecodeC, _Decode>(
    'compression_decode_buffer',
  );
  final src = calloc<Uint8>(stream.length + 1);
  final dst = calloc<Uint8>(expected + 64);
  try {
    src.asTypedList(stream.length).setAll(0, stream);
    final n = decode(dst, expected + 64, src, stream.length, nullptr, 0x801);
    return Uint8List.fromList(dst.asTypedList(n));
  } finally {
    calloc
      ..free(src)
      ..free(dst);
  }
}

/// `compression_stream` from `<compression.h>`.
@internal
final class CompressionStream extends Struct {
  external Pointer<Uint8> dst;
  @Size()
  external int dstSize;
  external Pointer<Uint8> src;
  @Size()
  external int srcSize;
  external Pointer<Void> state;
}

typedef _InitC = Int32 Function(Pointer<CompressionStream>, Int32, Int32);
typedef _Init = int Function(Pointer<CompressionStream>, int, int);
typedef _ProcessC = Int32 Function(Pointer<CompressionStream>, Int32);
typedef _Process = int Function(Pointer<CompressionStream>, int);
typedef _DestroyC = Int32 Function(Pointer<CompressionStream>);
typedef _Destroy = int Function(Pointer<CompressionStream>);

/// Decodes [stream] with libcompression's streaming API, handing out
/// [window]-byte output buffers the way CoreUI does. Returns the bytes
/// produced before the decoder finished or failed.
Uint8List _appleStreamDecode(Uint8List stream, int window) {
  final lib = DynamicLibrary.open('/usr/lib/libcompression.dylib');
  final init = lib.lookupFunction<_InitC, _Init>('compression_stream_init');
  final process = lib.lookupFunction<_ProcessC, _Process>(
    'compression_stream_process',
  );
  final destroy = lib.lookupFunction<_DestroyC, _Destroy>(
    'compression_stream_destroy',
  );
  final s = calloc<CompressionStream>();
  final src = calloc<Uint8>(stream.length + 1);
  final dst = calloc<Uint8>(window);
  final out = BytesBuilder(copy: false);
  try {
    src.asTypedList(stream.length).setAll(0, stream);
    expect(init(s, 1 /* DECODE */, 0x801 /* LZFSE */), 0);
    expect(s.ref.state, isNot(nullptr), reason: 'decoder state allocated');
    s.ref
      ..src = src
      ..srcSize = stream.length;
    while (true) {
      s.ref
        ..dst = dst
        ..dstSize = window;
      final status = process(s, 1 /* FINALIZE: all input is present */);
      final produced = window - s.ref.dstSize;
      out.add(Uint8List.fromList(dst.asTypedList(produced)));
      if (status != 0) break; // 1 = END, -1 = ERROR
    }
    destroy(s);
    return out.toBytes();
  } finally {
    calloc
      ..free(s)
      ..free(src)
      ..free(dst);
  }
}

void main() {
  final random = Random(191);

  Uint8List icon(int w, int h, {bool noise = false, bool flat = false}) {
    final stride = (w * 4 + 31) ~/ 32 * 32;
    final out = Uint8List(stride * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final o = y * stride + x * 4;
        if (flat) {
          out.setAll(o, [if (x < w ~/ 2) 0 else 200, 40, 90, 255]);
        } else if (noise) {
          for (var c = 0; c < 4; c++) {
            out[o + c] = random.nextInt(256);
          }
        } else {
          out.setAll(o, [x * 255 ~/ w, y * 255 ~/ h, (x ^ y) & 0xFF, 255]);
        }
      }
    }
    return out;
  }

  final cases = <String, Uint8List>{
    'empty': Uint8List(0),
    'one byte': Uint8List.fromList([7]),
    'zeros': Uint8List(100000),
    // 192 rows of 1024 px = LzfseWriter.maxInputBytes, the KCBC chunk
    // size CsiWriter uses for 1024-wide icons.
    'gradient 1024 chunk': icon(1024, 192),
    'gradient odd': icon(29, 29),
    'noise': icon(180, 180, noise: true),
    'noise 1024 chunk': icon(1024, 192, noise: true),
    'flat halves 4096 rows': icon(20, 4096, flat: true),
    'flat 1024 chunk': icon(1024, 192, flat: true),
    'gradient 167 chunk': icon(167, 167),
  };
  for (var i = 0; i < 200; i++) {
    final n = random.nextInt(20000);
    final alphabet = 1 + random.nextInt(i.isEven ? 4 : 256);
    cases['random $i'] = Uint8List.fromList([
      for (var k = 0; k < n; k++) random.nextInt(alphabet),
    ]);
  }

  for (final MapEntry(key: name, value: data) in cases.entries) {
    test('libcompression decodes LzfseWriter output: $name', () {
      final decoded = _appleDecode(LzfseWriter.compress(data), data.length);
      expect(decoded.length, data.length);
      expect(decoded, orderedEquals(data));
    });
  }

  // CoreUI decodes KCBC chunks with the streaming API, which fails once an
  // LZVN-only stream produces more than 0xC0000 bytes, even though
  // compression_decode_buffer accepts the same stream. Odd windows make
  // process() calls straddle internal buffer boundaries.
  for (final MapEntry(key: name, value: data) in cases.entries) {
    for (final window in [4096, 65537, 100000, 1 << 21]) {
      test('streaming libcompression decodes $name (window $window)', () {
        final decoded = _appleStreamDecode(LzfseWriter.compress(data), window);
        expect(decoded.length, data.length);
        expect(decoded, orderedEquals(data));
      });
    }
  }
}
