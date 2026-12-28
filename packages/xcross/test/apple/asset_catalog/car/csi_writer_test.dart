// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/csi_writer.dart';

import 'lzfse_writer_test.dart';

/// Splits a CSI blob into its TLV map and payload.
(Map<int, int>, Uint8List) _parse(Uint8List csi) {
  final d = ByteData.sublistView(csi);
  final tlvLength = d.getUint32(168, Endian.little);
  final tlv = <int, int>{};
  for (var p = 184; p < 184 + tlvLength;) {
    final tag = d.getUint32(p, Endian.little);
    final len = d.getUint32(p + 4, Endian.little);
    tlv[tag] = d.getUint32(p + 4 + len, Endian.little); // last u32 of value
    p += 8 + len;
  }
  return (tlv, Uint8List.sublistView(csi, 184 + tlvLength));
}

Uint8List _pixels(int w, int h) =>
    Uint8List.fromList([for (var i = 0; i < w * h * 4; i++) 1 + i % 251]);

void _expectPadded(Uint8List rows, Uint8List bgra, int w, int h) {
  final stride = CsiWriter.rowBytes(w);
  expect(rows.length, stride * h);
  for (var y = 0; y < h; y++) {
    expect(
      Uint8List.sublistView(rows, y * stride, y * stride + w * 4),
      orderedEquals(Uint8List.sublistView(bgra, y * w * 4, (y + 1) * w * 4)),
    );
    expect(
      Uint8List.sublistView(rows, y * stride + w * 4, (y + 1) * stride),
      everyElement(0),
    );
  }
}

void main() {
  test('row bytes are 32-byte aligned like actool', () {
    expect(CsiWriter.rowBytes(10), 64);
    expect(CsiWriter.rowBytes(29), 128);
    expect(CsiWriter.rowBytes(180), 736);
    expect(CsiWriter.rowBytes(20), 96);
    expect(CsiWriter.rowBytes(1024), 4096);
    expect(CsiWriter.rowBytes(0), 0);
  });

  for (final (w, h) in [(10, 3), (29, 29), (20, 7), (1, 1), (8, 2)]) {
    test('uncompressed ${w}x$h stores padded rows', () {
      final bgra = _pixels(w, h);
      final (tlv, payload) = _parse(
        CsiWriter.image(
          name: 'a.png',
          width: w,
          height: h,
          scale: 1,
          opaque: false,
          bgra: bgra,
          compress: false,
        ),
      );
      expect(tlv[0x3EF], CsiWriter.rowBytes(w));
      final d = ByteData.sublistView(payload);
      expect(String.fromCharCodes(payload, 0, 4), 'MLEC');
      expect(d.getUint32(8, Endian.little), 0);
      final len = d.getUint32(12, Endian.little);
      _expectPadded(Uint8List.sublistView(payload, 16, 16 + len), bgra, w, h);
    });
  }

  test('large bitmaps are three equal chunks and the remaining rows', () {
    const w = 999; // 3996 bytes of pixels, 4000-byte stride
    const h = 700;
    final bgra = Uint8List(w * h * 4);
    for (var i = 0; i < bgra.length; i += 4) {
      bgra.setAll(i, [10, 20, 30, 255]);
    }
    final (tlv, payload) = _parse(
      CsiWriter.image(
        name: 'big.png',
        width: w,
        height: h,
        scale: 2,
        opaque: true,
        bgra: bgra,
      ),
    );
    final stride = CsiWriter.rowBytes(w);
    expect(tlv[0x3EF], stride);
    final d = ByteData.sublistView(payload);
    expect(String.fromCharCodes(payload, 0, 4), 'MLEC');
    expect(d.getUint32(4, Endian.little), 3);
    expect(d.getUint32(8, Endian.little), 4);
    final chunks = d.getUint32(12, Endian.little);
    expect(chunks, 4);
    final all = BytesBuilder();
    var p = 16;
    for (var c = 0; c < chunks; c++) {
      expect(String.fromCharCodes(payload, p, p + 4), 'KCBC');
      final rows = d.getUint32(p + 12, Endian.little);
      final size = d.getUint32(p + 16, Endian.little);
      final part = LzfseTestDecoder.decode(
        Uint8List.sublistView(payload, p + 20, p + 20 + size),
      );
      expect(rows, c < 3 ? 233 : 1);
      expect(part.length, rows * stride);
      all.add(part);
      p += 20 + size;
    }
    _expectPadded(all.toBytes(), bgra, w, h);
  });

  test('deepmap2 stores tight GA8 bytes raw or in one LZFSE stream', () {
    for (final (width, height) in [(1, 1), (32, 8), (33, 8), (65536, 1)]) {
      final (_, payload) = _parse(
        CsiWriter.image(
          name: 'gray',
          width: width,
          height: height,
          scale: 1,
          opaque: true,
          deepmap: true,
          bgra: Uint8List(width * height * 4)
            ..fillRange(0, width * height * 4, 255),
        ),
      );
      final d = ByteData.sublistView(payload);
      if (width == 33 || width == 65536) {
        expect(d.getUint32(8, Endian.little), width == 33 ? 1 : 4);
        continue;
      }
      expect(d.getUint32(8, Endian.little), 11);
      expect(d.getUint32(12, Endian.little), payload.length - 16);
      expect(d.getUint32(24, Endian.little), payload.length - 32);
      expect(String.fromCharCodes(payload, 32, 36), 'dmp2');
      expect(payload[36], width == 1 ? 1 : 3);
      expect(d.getUint16(40, Endian.little), width);
      expect(d.getUint16(42, Endian.little), height);
      final bytes = width == 1
          ? payload.sublist(44)
          : LzfseTestDecoder.decode(payload.sublist(48));
      expect(bytes, List.filled(width * height * 2, 255));
    }
  });

  test('gray alpha rows preserve premultiplication and padding', () {
    final csi = CsiWriter.image(
      name: 'gray',
      width: 2,
      height: 2,
      scale: 1,
      opaque: false,
      compress: false,
      bgra: Uint8List.fromList([
        0,
        0,
        0,
        0,
        60,
        60,
        60,
        120,
        255,
        255,
        255,
        255,
        0,
        0,
        0,
        255,
      ]),
    );
    final (tlv, payload) = _parse(csi);
    expect(ByteData.sublistView(csi).getUint32(24, Endian.little), 0x47413820);
    expect(ByteData.sublistView(csi).getUint32(28, Endian.little), 2);
    expect(tlv[0x3EF], 32);
    expect(payload.sublist(16), [
      0,
      0,
      60,
      120,
      ...Uint8List(28),
      255,
      255,
      0,
      255,
      ...Uint8List(28),
    ]);
  });

  test('1024-wide images use 341-row chunks', () {
    const w = 1024;
    const h = 1024;
    final bgra = Uint8List(w * h * 4)..setAll(w * h * 4 - 4, [0, 1, 0, 255]);
    final (_, payload) = _parse(
      CsiWriter.image(
        name: 'icon.png',
        width: w,
        height: h,
        scale: 1,
        opaque: false,
        bgra: bgra,
      ),
    );
    final d = ByteData.sublistView(payload);
    expect(d.getUint32(12, Endian.little), 4);
    expect(d.getUint32(16 + 12, Endian.little), 341);
  });

  test('large bitmaps LZFSE cannot shrink are stored uncompressed', () {
    var state = 1;
    final bgra = Uint8List.fromList([
      for (var i = 0; i < 1024 * 1024 * 4; i++)
        (state = (state * 1103515245 + 12345) & 0x7fffffff) >> 16 & 255,
    ]);
    final (_, payload) = _parse(
      CsiWriter.image(
        name: 'noise.png',
        width: 1024,
        height: 1024,
        scale: 1,
        opaque: false,
        bgra: bgra,
      ),
    );
    final d = ByteData.sublistView(payload);
    expect(d.getUint32(8, Endian.little), 0);
    expect(payload.sublist(16), bgra);
  });

  test('rejects pixel buffers of the wrong size', () {
    expect(
      () => CsiWriter.image(
        name: 'x',
        width: 2,
        height: 2,
        scale: 1,
        opaque: true,
        bgra: Uint8List(15),
      ),
      throwsArgumentError,
    );
  });
  test('a 0x0 image stores an empty uncompressed bitmap', () {
    final (tlv, payload) = _parse(
      CsiWriter.image(
        name: 'empty.png',
        width: 0,
        height: 0,
        scale: 1,
        opaque: false,
        bgra: Uint8List(0),
      ),
    );
    expect(tlv[0x3EF], 0);
    final d = ByteData.sublistView(payload);
    expect(String.fromCharCodes(payload, 0, 4), 'MLEC');
    expect(d.getUint32(8, Endian.little), 0, reason: 'no compression');
    expect(d.getUint32(12, Endian.little), 0);
    expect(payload.length, 16);
  });

  test('tiny bitmaps store run lengths and share repeated rows', () {
    // Four pixels are a run, three are not.
    final row = [
      for (final v in [1, 1, 1, 1, 2, 2, 2]) ...[v, 0, 0, 255],
    ];
    final (_, payload) = _parse(
      CsiWriter.image(
        name: 'tiny.png',
        width: 7,
        height: 2,
        scale: 1,
        opaque: true,
        bgra: Uint8List.fromList([...row, ...row]),
      ),
    );
    final d = ByteData.sublistView(payload);
    int word(int i) => d.getUint32(i, Endian.little);
    expect(
      [for (var i = 4; i < 48; i += 4) word(i)],
      [
        2, 1, 44, // flags, compression, length
        4, 7, 2, // format, width, height
        20, 20, // row offsets
        0x80000004, 0xff000001, // run
        3,
      ],
    );
    expect(payload.length, 16 + 44);
  });

  test('bitmaps under 4096 pixels are one LZFSE stream', () {
    final bgra = _pixels(57, 57);
    final (_, payload) = _parse(
      CsiWriter.image(
        name: 'small.png',
        width: 57,
        height: 57,
        scale: 1,
        opaque: true,
        bgra: bgra,
      ),
    );
    final d = ByteData.sublistView(payload);
    expect(d.getUint32(4, Endian.little), 2);
    expect(d.getUint32(8, Endian.little), 4);
    expect(d.getUint32(12, Endian.little), payload.length - 16);
    _expectPadded(LzfseTestDecoder.decode(payload.sublist(16)), bgra, 57, 57);
  });
}
