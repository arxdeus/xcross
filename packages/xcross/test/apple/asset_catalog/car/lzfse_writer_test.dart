// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/lzfse_writer.dart';

/// Test-side LZFSE decoder for the block kinds [LzfseWriter] emits (`bvx2`, `bvxn`,
/// `bvx-`, `bvx$`), implementing the full LZVN opcode table so it also
/// rejects encoder output that would hit an opcode we did not mean to emit.
@internal
abstract final class LzfseTestDecoder {
  static Uint8List decode(Uint8List stream) {
    final out = <int>[];
    final data = ByteData.sublistView(stream);
    var p = 0;
    while (true) {
      final magic = String.fromCharCodes(stream, p, p + 4);
      switch (magic) {
        case r'bvx$':
          return Uint8List.fromList(out);
        case 'bvx-':
          final n = data.getUint32(p + 4, Endian.little);
          out.addAll(stream.sublist(p + 8, p + 8 + n));
          p += 8 + n;
        case 'bvx2':
          p = _decodeV2(data, p, out);
        case 'bvxn':
          final raw = data.getUint32(p + 4, Endian.little);
          final size = data.getUint32(p + 8, Endian.little);
          final block = _lzvn(stream.sublist(p + 12, p + 12 + size));
          expect(block.length, raw);
          out.addAll(block);
          p += 12 + size;
        default:
          fail('unexpected block $magic at $p');
      }
    }
  }

  static Uint8List _lzvn(Uint8List s) {
    final out = <int>[];
    var p = 0;
    var d = 0;
    void copy(int literals, int match, int distance) {
      out.addAll(s.sublist(p, p + literals));
      p += literals;
      if (match > 0) {
        expect(distance, inInclusiveRange(1, out.length));
        for (var i = 0; i < match; i++) {
          out.add(out[out.length - distance]);
        }
      }
    }

    while (true) {
      final op = s[p];
      if (op == 0x06) return Uint8List.fromList(out); // eos
      if (op == 0x0E || op == 0x16) {
        p++; // nop
        continue;
      }
      final low = op & 7;
      if (op >= 0xF0) {
        if (op == 0xF0) {
          final m = s[p + 1] + 16;
          p += 2;
          copy(0, m, d);
        } else {
          p++;
          copy(0, op & 0x0F, d);
        }
      } else if (op >= 0xE0) {
        if (op == 0xE0) {
          final l = s[p + 1] + 16;
          p += 2;
          copy(l, 0, 0);
        } else {
          p++;
          copy(op & 0x0F, 0, 0);
        }
      } else if (op >= 0xA0 && op < 0xC0) {
        // med_d
        final l = (op >> 3) & 3;
        final w = s[p + 1] | s[p + 2] << 8;
        final m = ((op & 7) << 2 | (w & 3)) + 3;
        d = w >> 2;
        p += 3;
        copy(l, m, d);
      } else if (op >= 0x70 && op < 0x80 || op >= 0xD0 && op < 0xE0) {
        fail('undefined LZVN opcode ${op.toRadixString(16)}');
      } else if (low == 7) {
        // lrg_d
        final l = op >> 6;
        final m = ((op >> 3) & 7) + 3;
        d = s[p + 1] | s[p + 2] << 8;
        p += 3;
        copy(l, m, d);
      } else if (low == 6) {
        // pre_d
        final l = op >> 6;
        final m = ((op >> 3) & 7) + 3;
        p++;
        copy(l, m, d);
      } else {
        // sml_d
        final l = op >> 6;
        final m = ((op >> 3) & 7) + 3;
        d = low << 8 | s[p + 1];
        p += 2;
        copy(l, m, d);
      }
    }
  }
}

int _decodeV2(ByteData data, int at, List<int> out) {
  final start = out.length;
  final a = data.getUint64(at + 8, Endian.little);
  final b = data.getUint64(at + 16, Endian.little);
  final c = data.getUint64(at + 24, Endian.little);
  final headerEnd = at + (c & 0xffffffff);
  final literalEnd = headerEnd + ((a >> 20) & 0xfffff);
  final end = literalEnd + ((b >> 40) & 0xfffff);
  var cursor = (at + 32) * 8;
  int read(int width) {
    var value = 0;
    for (var i = 0; i < width; i++) {
      value |= ((data.getUint8(cursor >> 3) >> (cursor & 7)) & 1) << i;
      cursor++;
    }
    return value;
  }

  int frequency() {
    if (read(1) == 0) return read(1);
    if (read(1) == 0) return 2 + read(1);
    if (read(1) == 0) return 4 + read(2);
    if (read(1) == 0) return 8 + read(4);
    return 24 + read(10);
  }

  List<(int, int)> table(int n, int states) {
    final entries = <(int, int)>[];
    for (var symbol = 0; symbol < n; symbol++) {
      final f = frequency();
      for (var j = 0; j < f; j++) {
        entries.add((symbol, f + j));
      }
    }
    expect(entries.length, states);
    return entries;
  }

  final lengths = table(20, 64);
  final matches = table(20, 64);
  final distances = table(64, 256);
  final bytes = table(256, 1024);
  expect((cursor + 7) ~/ 8, headerEnd);
  int pop(int width) {
    cursor -= width;
    final value = read(width);
    cursor -= width;
    return value;
  }

  final states = [
    for (var i = 0; i < 4; i++) (b >> (10 * i)) & 1023,
    for (var i = 0; i < 3; i++) (c >> (32 + 10 * i)) & 1023,
  ];
  int symbol(int lane, List<(int, int)> table) {
    final (value, index) = table[states[lane]];
    var next = index;
    while (next < table.length) {
      next = (next << 1) | pop(1);
    }
    states[lane] = next - table.length;
    return value;
  }

  cursor = literalEnd * 8 - 7 + (a >> 60);
  final literals = [
    for (var i = 0; i < (a & 0xfffff); i++) symbol(i % 4, bytes),
  ];
  expect(cursor, headerEnd * 8);
  cursor = end * 8 - 7 + (b >> 60);
  var d = 0;
  var offset = 0;
  for (var i = 0; i < ((a >> 40) & 0xfffff); i++) {
    final l = symbol(4, lengths);
    final literalCount = l < 16
        ? l
        : const [16, 20, 28, 60][l - 16] + pop(const [2, 3, 5, 8][l - 16]);
    final m = symbol(5, matches);
    final matchCount = m < 16
        ? m
        : const [16, 24, 56, 312][m - 16] + pop(const [3, 5, 8, 11][m - 16]);
    final code = symbol(6, distances);
    if (code != 0) {
      final width = code ~/ 4;
      d = ((4 + code % 4) << width) - 4 + pop(width);
    }
    out.addAll(literals.getRange(offset, offset + literalCount));
    offset += literalCount;
    expect(d, inInclusiveRange(1, out.length));
    for (var j = 0; j < matchCount; j++) {
      out.add(out[out.length - d]);
    }
  }
  expect(cursor, (literalEnd + 8) * 8);
  expect(states, everyElement(0));
  expect(out.length - start, data.getUint32(at + 4, Endian.little));
  return end;
}

/// The rows of a run length, LZFSE or chunked LZFSE `MLEC` [payload].
@internal
// ignore: unreachable_from_main
Uint8List decodeBitmap(Uint8List payload) {
  final d = ByteData.sublistView(payload);
  int word(int at) => d.getUint32(at, Endian.little);
  expect(String.fromCharCodes(payload, 0, 4), 'MLEC');
  final out = BytesBuilder();
  if (word(8) == 1) {
    final size = word(16) == 3 ? 2 : 4;
    for (var row = 0; row < word(24); row++) {
      var at = 16 + word(28 + row * 4);
      for (var x = 0; x < word(20);) {
        final count = word(at) & 0xFFFFFF;
        final run = word(at) >> 31 == 1;
        at += 4;
        for (var i = 0; i < count; i++) {
          final from = run ? at : at + i * size;
          out.add(payload.sublist(from, from + size));
        }
        at += (run ? 1 : count) * size;
        x += count;
      }
    }
    return out.toBytes();
  }
  expect(word(8), 4, reason: 'LZFSE');
  if (word(4) & 1 == 0) return LzfseTestDecoder.decode(payload.sublist(16));
  var at = 16;
  for (var i = 0; i < word(12); i++) {
    final length = word(at + 16);
    out.add(
      LzfseTestDecoder.decode(payload.sublist(at + 20, at + 20 + length)),
    );
    at += 20 + length;
  }
  return out.toBytes();
}

/// Bytes in runs and noise, across the 4096 byte and 768 KiB limits the
/// encoder changes its behavior at.
@internal
List<(String, Uint8List, String)> lzfseGoldens() {
  Uint8List bytes(int length, int Function(int i, int random) next) {
    var state = 1;
    return Uint8List.fromList([
      for (var i = 0; i < length; i++)
        next(i, state = (state * 1103515245 + 12345) & 0x7fffffff) & 0xFF,
    ]);
  }

  int argb(int i, int random) => i % 4 == 3 ? 255 : random >> 16;
  int gradient(int i, int random) => switch (i % 4) {
    0 => i ~/ 512,
    1 => i ~/ 64 + (random >> 16) % 6,
    2 => i ~/ 4096,
    _ => 255,
  };
  int flat(int i, int random) => i ~/ 300000 + (i % 4) * 40;
  return [
    (
      'small gradient',
      bytes(3000, gradient),
      'c9f968065fd38ba3ccf84a1669db0e493f4feebbf98f473396603c2ffb5e5e54',
    ),
    (
      'gradient',
      bytes(400000, gradient),
      '3fa378ce6ff72789053c6aee67958e520829a6aee85903aaec6621568f02917b',
    ),
    (
      'noise',
      bytes(300000, argb),
      '9cbf6b812ed13239a06cc4955bca9370ee4dd98640ba2b659c70783346630734',
    ),
    (
      'long gradient',
      bytes(1396736, gradient),
      '087de67ca9aeaf0bb542a1b7934bea2629d751e122e9a1cb2d5ae2571715d330',
    ),
    (
      'long runs',
      bytes(1396736, flat),
      '4af463f6be11d621e73615ed6a45b5fb33ff402c7c7da207cef934ba58b67ed2',
    ),
  ];
}

void main() {
  Uint8List roundTrip(Uint8List data) =>
      LzfseTestDecoder.decode(LzfseWriter.compress(data));

  test('round-trips empty, tiny and incompressible data', () {
    final random = Random(7);
    for (final data in [
      Uint8List(0),
      Uint8List.fromList([1, 2, 3]),
      Uint8List.fromList(List.generate(5000, (_) => random.nextInt(256))),
    ]) {
      expect(roundTrip(data), data);
    }
  });

  test('encodes short distances and repeated matches compactly', () {
    final input = Uint8List.fromList('abcdabcdXbcdXbcdX'.codeUnits);
    expect(roundTrip(input), input);
    expect(LzfseWriter.lzvn(input).length, lessThan(26));
    for (final distance in [0x5ff, 0x600]) {
      final bytes = Uint8List(distance + 8)
        ..setAll(0, [1, 2, 3, 4, 5, 6, 7, 8]);
      bytes.setRange(distance, distance + 8, bytes);
      expect(roundTrip(bytes), bytes);
    }
  });

  test(
    'uses v2 for biased literals spanning blocks and keeps tiny LZVN streams',
    () {
      final random = Random(72);
      final data = Uint8List.fromList(
        List.generate(120000, (_) => random.nextInt(64)),
      );
      final encoded = LzfseWriter.compress(data);
      expect(String.fromCharCodes(encoded, 0, 4), 'bvx2');
      expect(encoded.length, lessThan(95000));
      expect(LzfseTestDecoder.decode(encoded), data);
      final tiny = LzfseWriter.compress(Uint8List(512));
      expect(String.fromCharCodes(tiny, 0, 4), 'bvxn');
    },
  );

  // Hashes of what libcompression's streaming encoder writes on macOS 26.
  test('writes the same streams as Apple', () {
    for (final (name, data, hash) in lzfseGoldens()) {
      expect(
        sha256.convert(LzfseWriter.compress(data)).toString(),
        hash,
        reason: name,
      );
    }
  });

  test('compresses flat and patterned pixels and round-trips them', () {
    final flat = Uint8List.fromList(
      List.generate(1024 * 64 * 4, (i) => [0, 200, 0, 255][i % 4]),
    );
    final compressed = LzfseWriter.compress(flat);
    expect(compressed.length, lessThan(flat.length ~/ 50));
    expect(LzfseTestDecoder.decode(compressed), flat);

    final random = Random(3);
    final palette = [
      for (var i = 0; i < 4; i++)
        [for (var c = 0; c < 4; c++) random.nextInt(256)],
    ];
    final mixed = Uint8List.fromList([
      for (var i = 0; i < 40000; i++)
        ...palette[(i ~/ (1 + random.nextInt(40))) % 4],
    ]);
    expect(roundTrip(mixed), mixed);
  });
}
