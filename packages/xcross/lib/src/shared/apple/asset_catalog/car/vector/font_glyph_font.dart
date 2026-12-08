// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/font_cff.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/font_truetype.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/font_type1.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';

/// Glyph outlines of an embedded font program: TrueType (`glyf`),
/// OpenType CFF, bare CFF (PDF FontFile3 /Type1C, /CIDFontType0C) or
/// Type 1 (PDF FontFile, PFA or PFB).
///
/// Paths are in glyph units with y up; [fontMatrix] maps them to text space
/// where 1 unit is 1 em (the PDF font matrix).
@internal
abstract class GlyphFont {
  /// Detects the format of [bytes]. Throws [FormatException] when the data
  /// is not a supported font program.
  static GlyphFont parse(Uint8List bytes) {
    try {
      return _parse(bytes);
      // Truncated tables surface as typed-data range errors.
      // ignore: avoid_catching_errors
    } on RangeError catch (e) {
      throw FormatException('truncated or corrupt font program ($e)');
      // ignore: avoid_catching_errors
    } on ArgumentError catch (e) {
      throw FormatException('corrupt font program ($e)');
    }
  }

  static GlyphFont _parse(Uint8List bytes) {
    if (bytes.length < 4) throw const FormatException('font data too short');
    final tag = String.fromCharCodes(bytes.sublist(0, 4));
    final sfnt =
        (bytes[0] == 0 && bytes[1] == 1 && bytes[2] == 0 && bytes[3] == 0) ||
        tag == 'true' ||
        tag == 'OTTO' ||
        tag == 'ttcf' ||
        tag == 'typ1';
    if (sfnt) return SfntFont.parse(bytes);
    if (bytes[0] == 0x80 && bytes[1] == 1) return Type1Font.parse(bytes);
    if (bytes[0] == 0x25 && bytes[1] == 0x21) return Type1Font.parse(bytes);
    // CFF header: major version 1, header size >= 4.
    if (bytes[0] == 1 && bytes[2] >= 4) return CffFont.parse(bytes);
    throw const FormatException('unrecognized font program');
  }

  /// Glyph units to text space (1 = 1 em).
  Affine get fontMatrix;

  int get glyphCount;

  /// The outline of glyph [gid] (empty when out of range or blank).
  VectorPath glyphPath(int gid);

  /// Advance width in glyph units.
  double advanceWidth(int gid);

  /// Via a Unicode cmap (3,10 / 3,1 / 0,x), when the font has one.
  int? glyphForUnicode(int codePoint);

  /// A single-byte character code via a (3,0) symbol or (1,0) Mac cmap, or
  /// the font's built-in encoding (CFF / Type 1).
  int? glyphForCharCode(int code);

  /// Via glyph names (`post`, CFF charset, Type 1 CharStrings).
  int? glyphForName(String name);

  /// For CID-keyed CFF: the glyph whose charset entry is [cid]. Otherwise
  /// CIDs are glyph ids.
  int? glyphForCid(int cid) => cid >= 0 && cid < glyphCount ? cid : null;

  /// The built-in encoding (code -> glyph name), if the font has one.
  List<String?>? get builtinEncoding => null;
}

/// Big-endian reader over font data.
@internal
final class FontReader {
  FontReader(this.bytes, [this.pos = 0]);

  final Uint8List bytes;
  int pos;

  void _need(int n) {
    if (pos < 0 || pos + n > bytes.length) {
      throw const FormatException('truncated font data');
    }
  }

  int u8() {
    _need(1);
    return bytes[pos++];
  }

  int u16() {
    _need(2);
    final v = (bytes[pos] << 8) | bytes[pos + 1];
    pos += 2;
    return v;
  }

  int i16() {
    final v = u16();
    return v >= 0x8000 ? v - 0x10000 : v;
  }

  int u24() {
    _need(3);
    final v = (bytes[pos] << 16) | (bytes[pos + 1] << 8) | bytes[pos + 2];
    pos += 3;
    return v;
  }

  int u32() {
    _need(4);
    final v =
        (bytes[pos] << 24) |
        (bytes[pos + 1] << 16) |
        (bytes[pos + 2] << 8) |
        bytes[pos + 3];
    pos += 4;
    return v;
  }

  int offset(int size) => switch (size) {
    1 => u8(),
    2 => u16(),
    3 => u24(),
    4 => u32(),
    _ => throw FormatException('bad offset size $size'),
  };
}
