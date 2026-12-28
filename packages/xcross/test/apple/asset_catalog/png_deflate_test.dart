// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/png_deflate.dart';

import '../support/icon_samples.dart';

/// Input length, then SHA-256 of zlib 1.2.12's output (level 9, memLevel 9,
/// `Z_FILTERED`, 15 window bits) ended by `Z_FINISH` and by `Z_SYNC_FLUSH`.
const _zlib = [
  (
    0,
    '9b4fb24edd6d1d8830e272398263cdbf026b97392cc35387b991dc0248a628f9',
    'eb6ab504da0b43841740cc4223263cb4f7e9953da3698ffe0776a661934c5ab8',
  ),
  (
    1,
    '40866d151b0e48beba1c16731bc5c6f1a5c542b91ffde506eacea92cde561578',
    '098fcac374b9627d3c06e53d509ac152ee9dfc1d5decee277cf2e9e6caca5ea0',
  ),
  (
    300,
    '09dea0fd20f03c574c62b33417da7a454a27684c9d34353eebd57166aad3cbc4',
    '20cd2e09be6759f92994081f04fc2f572482934082f54e1245372f7c2366959c',
  ),
  (
    70000,
    'ab5dc6ab79e404cc5f907bb12570c494303d6c82eae5c50882ead5b24849af3b',
    '72bb3513757ff81baa5bff3e86e3f8d35e44fbb521d7020c02b8a8aa24f205a6',
  ),
  (
    200000,
    '67ffc2a647066f65832503114d9584c28beb78a709358fa7e7f021169158891b',
    '7966a5a03a98ce4eca3539dcce7191e57dbf27ebf7dd49c8b6daac197d34dda2',
  ),
];

void main() {
  for (final (length, finished, flushed) in _zlib) {
    test('$length bytes compress like zlib', () {
      final input = IconSamples.deflateInput(length);
      final whole = PngDeflate.compress(input);
      final open = PngDeflate.compress(input, finish: false);
      expect('${sha256.convert(whole)}', finished);
      expect('${sha256.convert(open)}', flushed);
      expect(ZLibDecoder(raw: true).convert(whole), input);
    });
  }

  test('small windows never reach back too far', () {
    final input = IconSamples.deflateInput(20000);
    for (final bits in [9, 11, 14]) {
      final packed = PngDeflate.compress(input, windowBits: bits);
      expect(ZLibDecoder(raw: true, windowBits: bits).convert(packed), input);
    }
  });

  test('flushed halves join into one stream', () {
    final input = IconSamples.deflateInput(9000);
    final joined = [
      ...PngDeflate.compress(
        Uint8List.sublistView(input, 0, 4000),
        finish: false,
      ),
      ...PngDeflate.compress(Uint8List.sublistView(input, 4000)),
    ];
    expect(ZLibDecoder(raw: true).convert(joined), input);
  });
}
