// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' as archive;
import 'package:image_codec/shared/bitmap_source.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/png_deflate.dart';

/// Repacks a PNG the way `actool` does for loose app icons, byte for byte
/// (measured against Xcode 26.6).
///
/// * RGB and RGBA become `CgBI`: premultiplied BGRA in headerless deflate.
///   Gray, gray+alpha and 8-bit palettes keep their pixels and zlib framing.
/// * Rows are unfiltered. From 4096 pixels on they are split into two halves
///   that decode independently, located by an `iDOT` chunk.
/// * Metadata is rewritten in libpng's order.
@internal
final class LooseIconPng {
  LooseIconPng._(this._header);

  /// The repacked [png], or [png] itself where `actool` copies the file: bit
  /// depths other than 8, animations, anything that does not parse.
  static Uint8List pack(Uint8List png) {
    try {
      return _pack(png) ?? png;
    } on FormatException {
      return png;
    }
  }

  /// Encodes [image] like the icons `actool` renders itself: tagged as sRGB,
  /// with the pixel size in an `eXIf` chunk.
  static Uint8List encode(BitmapSource image) {
    final header = Uint8List(13);
    ByteData.sublistView(header)
      ..setUint32(0, image.width)
      ..setUint32(4, image.height)
      ..setUint8(8, 8)
      ..setUint8(9, 6);
    final stride = image.width * 4;
    final rows = Uint8List((stride + 1) * image.height);
    for (var y = 0; y < image.height; y++) {
      final at = y * (stride + 1) + 1;
      rows.setRange(at, at + stride, image.bgra, y * stride);
    }
    return LooseIconPng._(header)._write(
      (bytes: rows, opaque: image.opaque),
      [
        PngChunk('IHDR', header),
        PngChunk('sRGB', Uint8List(1)),
        PngChunk('eXIf', _exif(image.width, image.height)),
        PngChunk('IDAT', Uint8List(0)),
      ],
    );
  }

  /// Big-endian TIFF with an Exif directory: color space sRGB, width, height.
  static Uint8List _exif(int width, int height) => Uint8List.fromList([
    0x4d, 0x4d, 0, 0x2a, ..._uint32(8), //
    0, 1, 0x87, 0x69, 0, 4, ..._uint32(1), ..._uint32(26), ..._uint32(0),
    0, 3,
    0xa0, 0x01, 0, 3, ..._uint32(1), 0, 1, 0, 0,
    0xa0, 0x02, 0, 4, ..._uint32(1), ..._uint32(width),
    0xa0, 0x03, 0, 4, ..._uint32(1), ..._uint32(height),
    ..._uint32(0),
  ]);

  static const _signature = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
  static const _maxIdat = 1 << 19;
  static const _splitPixels = 4096;

  /// Rec. 709 primaries, which libpng writes next to every `sRGB` chunk.
  static const _srgbGamma = [0, 0, 0xb1, 0x8f];
  static const _srgbPrimaries = [
    0, 0, 0x7a, 0x26, 0, 0, 0x80, 0x84, 0, 0, 0xfa, 0, 0, 0, 0x80, 0xe8, //
    0, 0, 0x75, 0x30, 0, 0, 0xea, 0x60, 0, 0, 0x3a, 0x98, 0, 0, 0x17, 0x70,
  ];

  final Uint8List _header;
  final _out = BytesBuilder(copy: false);

  late final int _width = ByteData.sublistView(_header).getUint32(0);
  late final int _height = ByteData.sublistView(_header).getUint32(4);
  late final int _colorType = _header[9];
  late final bool _interlaced = _header[12] != 0;

  /// RGB and RGBA are stored in Apple's `CgBI` flavour.
  late final bool _native = _colorType == 2 || _colorType == 6;

  static Uint8List? _pack(Uint8List png) {
    if (png.length < 45) return null;
    for (var i = 0; i < _signature.length; i++) {
      if (png[i] != _signature[i]) return null;
    }
    final chunks = _readChunks(png);
    if (chunks == null || chunks.first.tag != 'IHDR') return null;
    final header = chunks.first.data;
    if (header.length != 13 || header[8] != 8 || header[12] > 1) return null;
    if (!const {0, 2, 3, 4, 6}.contains(header[9])) return null;
    return LooseIconPng._(header)._repack(chunks);
  }

  static List<PngChunk>? _readChunks(Uint8List png) {
    final data = ByteData.sublistView(png);
    final chunks = <PngChunk>[];
    for (var offset = 8; offset + 12 <= png.length;) {
      final end = offset + 12 + data.getUint32(offset);
      if (end > png.length) return null;
      final tag = String.fromCharCodes(png, offset + 4, offset + 8);
      chunks.add(
        PngChunk(tag, Uint8List.sublistView(png, offset + 8, end - 4)),
      );
      if (tag == 'IEND') return chunks;
      offset = end;
    }
    return null;
  }

  Uint8List? _repack(List<PngChunk> chunks) {
    // Apple's own flavour is packed already, and actool copies animations.
    if (chunks.any((c) => c.tag == 'CgBI' || c.tag == 'acTL')) return null;
    if (_width == 0 || _height == 0) return null;
    if (_find(chunks, 'IDAT') == null) return null;
    final idat = BytesBuilder(copy: false);
    for (final chunk in chunks) {
      if (chunk.tag == 'IDAT') idat.add(chunk.data);
    }
    final inflated = ZLibDecoder().convert(idat.takeBytes());
    final transparency = _find(chunks, 'tRNS')?.data;
    final rows = _rows(
      inflated is Uint8List ? inflated : Uint8List.fromList(inflated),
      _colorType == 2 && transparency?.length == 6 ? transparency : null,
    );
    return rows == null ? null : _write(rows, chunks);
  }

  Uint8List _write(
    ({Uint8List bytes, bool opaque}) rows,
    List<PngChunk> chunks,
  ) {
    _out.add(_signature);
    if (_native) _chunk('CgBI', [0x50, 0, 0x20, if (rows.opaque) 6 else 2]);
    _chunk('IHDR', [..._header]..[9] = _native ? 6 : _colorType);
    _writeMetadata(chunks);
    _writeRows(rows.bytes);
    _writeTrailer(chunks);
    _chunk('IEND', const []);
    return _out.takeBytes();
  }

  static PngChunk? _find(List<PngChunk> chunks, String tag) =>
      chunks.where((c) => c.tag == tag).firstOrNull;

  /// Unfilters [data] and converts it to the output format, each row still led
  /// by its (zero) filter byte.
  ({Uint8List bytes, bool opaque})? _rows(Uint8List data, Uint8List? key) {
    final channels = const {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[_colorType]!;
    final passes = _interlaced
        ? const [
            (0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), //
            (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2),
          ]
        : const [(0, 0, 1, 1)];
    final sizes = [
      for (final (x, y, dx, dy) in passes)
        if (x < _width && y < _height)
          ((_width - x + dx - 1) ~/ dx, (_height - y + dy - 1) ~/ dy),
    ];
    final outChannels = _native ? 4 : channels;
    final out = Uint8List(
      sizes.fold(0, (sum, s) => sum + (s.$1 * outChannels + 1) * s.$2),
    );
    var opaque = true;
    var from = 0;
    var to = 0;
    for (final (width, height) in sizes) {
      final stride = width * channels;
      var above = Uint8List(stride);
      for (var y = 0; y < height; y++) {
        if (from + 1 + stride > data.length) return null;
        final row = Uint8List.sublistView(data, from + 1, from + 1 + stride);
        if (!_unfilter(data[from], row, above, channels)) return null;
        above = row;
        from += 1 + stride;
        to++;
        if (!_native) {
          out.setRange(to, to + stride, row);
          to += stride;
          continue;
        }
        for (var i = 0; i < stride; i += channels) {
          final r = row[i];
          final g = row[i + 1];
          final b = row[i + 2];
          var alpha = 255;
          if (channels == 4) {
            alpha = row[i + 3];
            if (alpha != 255) opaque = false;
          } else if (key != null && r == key[1] && g == key[3] && b == key[5]) {
            // Apple leaves such an image flagged as opaque.
            alpha = 0;
          }
          out[to++] = (b * alpha + 127) ~/ 255;
          out[to++] = (g * alpha + 127) ~/ 255;
          out[to++] = (r * alpha + 127) ~/ 255;
          out[to++] = alpha;
        }
      }
    }
    return (bytes: out, opaque: opaque);
  }

  static bool _unfilter(int type, Uint8List row, Uint8List above, int bpp) {
    if (type > 4) return false;
    if (type == 0) return true;
    for (var i = 0; i < row.length; i++) {
      final left = i >= bpp ? row[i - bpp] : 0;
      final up = above[i];
      final int predicted;
      switch (type) {
        case 1:
          predicted = left;
        case 2:
          predicted = up;
        case 3:
          predicted = (left + up) >> 1;
        default:
          final corner = i >= bpp ? above[i - bpp] : 0;
          final a = (up - corner).abs();
          final b = (left - corner).abs();
          final c = (left + up - 2 * corner).abs();
          predicted = a <= b && a <= c
              ? left
              : b <= c
              ? up
              : corner;
      }
      row[i] += predicted;
    }
    return true;
  }

  /// Everything between `IHDR` and the pixels.
  void _writeMetadata(List<PngChunk> chunks) {
    final paletteAt = chunks.indexWhere((c) => c.tag == 'PLTE');
    final pixelsAt = chunks.indexWhere((c) => c.tag == 'IDAT');
    final split = paletteAt < 0 ? pixelsAt : paletteAt;
    final before = chunks.sublist(1, split);
    final head = chunks.sublist(1, pixelsAt);
    void copy(String tag) {
      final chunk = _find(head, tag);
      if (chunk != null) _chunk(tag, chunk.data);
    }

    final srgb = _find(head, 'sRGB');
    final bits = _find(head, 'sBIT')?.data;
    if (srgb != null) {
      _chunk('gAMA', _srgbGamma);
      _chunk('sRGB', srgb.data);
    } else {
      copy('gAMA');
      final profile = _find(head, 'iCCP');
      if (profile != null) _compressedText(profile);
    }
    if (bits != null) {
      _chunk('sBIT', [...bits, if (_colorType == 2 && bits.length == 3) 1]);
    }
    if (srgb != null) {
      _chunk('cHRM', _srgbPrimaries);
    } else {
      copy('cHRM');
    }
    before.where(_isForeign).forEach(_copy);
    copy('PLTE');
    if (!_native) _writeTransparency(_find(head, 'tRNS')?.data);
    copy('bKGD');
    copy('pHYs');
    copy('tIME');
    head.where(_isText).forEach(_compressedText);
    chunks.sublist(split, pixelsAt).where(_isForeign).forEach(_copy);
  }

  /// Opaque entries at the end of a palette's alpha table are implied.
  void _writeTransparency(Uint8List? alpha) {
    if (alpha == null) return;
    var length = alpha.length;
    if (_colorType == 3) {
      while (length > 0 && alpha[length - 1] == 255) {
        length--;
      }
    }
    if (length > 0) _chunk('tRNS', Uint8List.sublistView(alpha, 0, length));
  }

  void _writeTrailer(List<PngChunk> chunks) {
    final tail = chunks.sublist(chunks.lastIndexWhere((c) => c.tag == 'IDAT'));
    final time = _find(tail, 'tIME');
    if (time != null) _copy(time);
    tail.where(_isText).forEach(_compressedText);
  }

  static bool _isText(PngChunk chunk) =>
      chunk.tag == 'tEXt' || chunk.tag == 'zTXt';

  /// Chunks Apple's libpng does not know. The ones marked safe to copy (a
  /// lower case last letter, like `eXIf` and `iTXt`) survive.
  static bool _isForeign(PngChunk chunk) =>
      chunk.tag.codeUnitAt(3) & 0x20 != 0 &&
      !_isText(chunk) &&
      chunk.tag != 'pHYs';

  void _copy(PngChunk chunk) => _chunk(chunk.tag, chunk.data);

  /// Writes a text or profile chunk, recompressing the `zTXt` and `iCCP`
  /// payload. Apple drops the zlib framing there too in `CgBI` files.
  void _compressedText(PngChunk chunk) {
    if (chunk.tag == 'tEXt') return _copy(chunk);
    final data = chunk.data;
    final start = data.indexOf(0) + 2;
    if (start < 2 || start > data.length) {
      throw const FormatException('Bad compressed PNG chunk');
    }
    final payload = ZLibDecoder().convert(Uint8List.sublistView(data, start));
    _chunk(chunk.tag, [
      ...Uint8List.sublistView(data, 0, start),
      ..._deflate(Uint8List.fromList(payload), 15),
    ]);
  }

  /// [bytes] as one complete stream.
  Uint8List _deflate(Uint8List bytes, int windowBits) {
    final body = PngDeflate.compress(bytes, windowBits: windowBits);
    if (_native) return body;
    return (BytesBuilder(copy: false)
          ..add(_zlibHeader(windowBits))
          ..add(body)
          ..add(_uint32(archive.getAdler32(bytes))))
        .takeBytes();
  }

  static List<int> _zlibHeader(int windowBits) {
    final method = ((windowBits - 8) << 4) | 8;
    const maxLevel = 3 << 6;
    final check = 31 - ((method << 8) | maxLevel) % 31;
    return [method, maxLevel | check];
  }

  void _writeRows(Uint8List rows) {
    // Like libpng, claim no more window than the image fills.
    var windowBits = 15;
    if (!_native) {
      while (windowBits > 9 && rows.length <= 1 << (windowBits - 1)) {
        windowBits--;
      }
    }
    if (_interlaced || _height < 2 || _width * _height < _splitPixels) {
      _idat(_deflate(rows, windowBits));
      return;
    }
    final topRows = (_height + 1) ~/ 2;
    final split = topRows * (rows.length ~/ _height);
    final top = BytesBuilder(copy: false);
    if (!_native) top.add(_zlibHeader(windowBits));
    top.add(
      PngDeflate.compress(
        Uint8List.sublistView(rows, 0, split),
        windowBits: windowBits,
        finish: false,
      ),
    );
    final bottom = BytesBuilder(copy: false)
      ..add(
        PngDeflate.compress(
          Uint8List.sublistView(rows, split),
          windowBits: windowBits,
        ),
      );
    if (!_native) bottom.add(_uint32(archive.getAdler32(rows)));

    // Offsets count from the iDOT chunk itself, which takes 40 bytes.
    const table = 40;
    final idats = (top.length + _maxIdat - 1) ~/ _maxIdat;
    _chunk('iDOT', [
      for (final value in [
        2, 0, topRows, table, topRows, _height - topRows, //
        table + 12 * idats + top.length,
      ])
        ..._uint32(value),
    ]);
    _idat(top.takeBytes());
    _idat(bottom.takeBytes());
  }

  void _idat(Uint8List stream) {
    for (var at = 0; at < stream.length; at += _maxIdat) {
      final end = at + _maxIdat;
      _chunk(
        'IDAT',
        Uint8List.sublistView(
          stream,
          at,
          end < stream.length ? end : stream.length,
        ),
      );
    }
  }

  static Uint8List _uint32(int value) =>
      (ByteData(4)..setUint32(0, value)).buffer.asUint8List();

  void _chunk(String tag, List<int> data) {
    final name = ascii.encode(tag);
    _out
      ..add(_uint32(data.length))
      ..add(name)
      ..add(data)
      ..add(_uint32(archive.getCrc32(data, archive.getCrc32(name))));
  }
}

/// One chunk of a PNG file.
@internal
final class PngChunk {
  const PngChunk(this.tag, this.data);

  final String tag;
  final Uint8List data;
}
