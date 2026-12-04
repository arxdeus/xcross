// Verifies LzfseWriter against Apple's real LZFSE decoder.
// ignore_for_file: avoid_private_typedef_functions
@TestOn('mac-os')
library;

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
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
    'gradient 1024': icon(1024, 341),
    'gradient odd': icon(29, 29),
    'noise': icon(180, 180, noise: true),
    'flat halves 4096 rows': icon(20, 4096, flat: true),
    'flat 1024': icon(1024, 1024, flat: true),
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
}
