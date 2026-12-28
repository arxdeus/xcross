// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/lzfse_writer.dart';

/// CoreUI rendition key attributes (`kCRTheme*Name`) xcross writes.
@internal
abstract final class CarAttribute {
  static const element = 1;
  static const part = 2;
  static const appearance = 7;
  static const dimension1 = 8;
  static const dimension2 = 9;
  static const scale = 12;
  static const localization = 13;
  static const idiom = 15;
  static const subtype = 16;
  static const identifier = 17;
}

/// `kCRThemeIdiom*` values.
@internal
abstract final class CarIdiom {
  static const universal = 0;
  static const phone = 1;
  static const pad = 2;
  static const tv = 3;
  static const car = 4;
  static const watch = 5;
  static const marketing = 6;
  static const mac = 7;
  static const vision = 8;
}

/// Element/part numbers `actool` uses for the asset kinds xcross writes.
@internal
abstract final class CarPart {
  static const packedElement = 9;
  static const element = 85;
  static const image = 181;
  static const color = 217;
  static const multisizedImage = 218;
  static const iconImage = 220;

  /// The vector rendition `actool` keeps when an image set preserves vector
  /// data (with scale 1); without it the vector copy is a part [image]
  /// rendition with no scale.
  static const vectorImage = 42;
}

/// CSI rendition layouts.
@internal
abstract final class CarLayout {
  static const packedLink = 1003;
  static const packedImage = 1004;
  static const image = 12;
  static const vector = 9;
  static const color = 1009;
  static const multisizedImage = 1010;
}

/// Encodes CSI (`CTSI`) rendition blobs, the values of the `RENDITIONS` tree.
///
/// All CSI fields are little-endian.
@internal
abstract final class CsiWriter {
  static const _headerSize = 184;

  /// Bytes per row of a [width] pixel BGRA bitmap: aligned to 32 bytes, as
  /// `actool` writes it.
  static int rowBytes(int width) => _stride(width * 4);

  static int _stride(int bytes) => (bytes + 31) ~/ 32 * 32;

  /// A bitmap rendition holding [bgra] (premultiplied BGRA, tightly packed
  /// row-major) of [width]x[height] pixels. Rows are stored padded to
  /// [rowBytes] with zeros.
  static Uint8List image({
    required String name,
    required int width,
    required int height,
    required int scale,
    required bool opaque,
    required Uint8List bgra,
    bool icon = false,
    bool compress = true,
    bool deepmap = false,
    int? flags,
  }) {
    final packed = width * 4;
    if (bgra.length != packed * height) {
      throw ArgumentError.value(
        bgra.length,
        'bgra',
        'expected ${packed * height} bytes for ${width}x$height',
      );
    }
    final gray = isGray(bgra);
    final stride = _stride(gray ? width * 2 : packed);
    final useDeepmap =
        deepmap &&
        compress &&
        gray &&
        (stride == width * 2 || height == 1) &&
        width <= 0xffff &&
        height <= 0xffff;
    final pixels = gray
        ? _grayRows(bgra, width, height, stride)
        : _padRows(bgra, packed, height, stride);
    final tlv = _imageTlv(width, height, stride: stride);
    Uint8List? compressed;
    if (useDeepmap) {
      compressed = _deepmapGray(
        Uint8List.sublistView(pixels, 0, width * height * 2),
        width,
        height,
        opaque,
      );
    } else if (compress && pixels.isNotEmpty) {
      compressed = _bitmapPayload(
        pixels,
        width: width,
        height: height,
        stride: stride,
        gray: gray,
        opaque: opaque,
      );
    }
    final payload =
        compressed ??
        (CarByteSink()
              ..ascii('MLEC')
              ..u32(opaque ? 2 : 0) // flags: bit 1 marks an opaque bitmap
              ..u32(0) // compression: none
              ..u32(pixels.length)
              ..bytes(pixels))
            .toBytes();
    return _rendition(
      name: name,
      // actool sets bit 4 (template mode "automatic") on image set bitmaps.
      flags: flags ?? (icon ? 0 : imageFlags()),
      width: width,
      height: height,
      scale: scale * 100,
      pixelFormat: gray ? 0x47413820 : 0x41524742,
      colorSpace: gray ? 2 : 1,
      layout: CarLayout.image,
      tlv: tlv,
      payload: payload,
    );
  }

  static Uint8List _imageTlv(
    int width,
    int height, {
    int? stride,
    Uint8List? link,
    bool atlas = false,
  }) {
    final tlv = CarByteSink()
      ..u32(0x3E9)
      ..u32(20)
      ..u32(1)
      ..u32(0)
      ..u32(0)
      ..u32(atlas ? 0 : width)
      ..u32(atlas ? 0 : height);
    if (!atlas) {
      tlv
        ..u32(0x3EB)
        ..u32(28)
        ..u32(1)
        ..u32(0)
        ..u32(0)
        ..u32(0)
        ..u32(0)
        ..u32(width)
        ..u32(height);
    }
    if (link != null) {
      tlv
        ..u32(0x3F2)
        ..u32(link.length)
        ..bytes(link);
    }
    tlv
      ..u32(0x3EC)
      ..u32(8)
      ..u32(0)
      ..f32(1)
      ..u32(0x3EE)
      ..u32(4)
      ..u32(1);
    if (stride != null) {
      tlv
        ..u32(0x3EF)
        ..u32(4)
        ..u32(stride);
    }
    return tlv.toBytes();
  }

  static Uint8List packedImage({
    required String name,
    required int width,
    required int height,
    required int scale,
    required bool opaque,
    required bool gray,
    required Uint8List pixels,
  }) {
    final packed = width * (gray ? 2 : 4);
    if (pixels.length != packed * height) {
      throw ArgumentError.value(pixels.length, 'pixels');
    }
    final stride = _stride(packed);
    return _rendition(
      name: name,
      flags: 0,
      width: width,
      height: height,
      scale: scale * 100,
      pixelFormat: gray ? 0x47413820 : 0x41524742,
      colorSpace: gray ? 2 : 1,
      layout: CarLayout.packedImage,
      tlv: _imageTlv(width, height, stride: stride, atlas: true),
      payload: _bitmapPayload(
        _padRows(pixels, packed, height, stride),
        width: width,
        height: height,
        stride: stride,
        gray: gray,
        opaque: opaque,
      ),
    );
  }

  static Uint8List packedLink({
    required String name,
    required int size,
    required int x,
    required int y,
    required int scale,
    required int idiom,
    required int dimension,
    required bool gray,
  }) {
    final key = CarByteSink()
      ..u16(CarAttribute.element)
      ..u16(CarPart.packedElement)
      ..u16(CarAttribute.part)
      ..u16(CarPart.image);
    if (dimension != 0) {
      key
        ..u16(CarAttribute.dimension1)
        ..u16(dimension);
    }
    key
      ..u16(CarAttribute.scale)
      ..u16(scale)
      ..u16(CarAttribute.idiom)
      ..u16(idiom)
      ..u32(0);
    final link = CarByteSink()
      ..ascii('KLNI')
      ..u32(0)
      ..u32(x)
      ..u32(y)
      ..u32(size)
      ..u32(size)
      ..u16(CarAttribute.scale)
      ..u32(key.length)
      ..bytes(key.toBytes());
    return _rendition(
      name: name,
      flags: 0,
      width: size,
      height: size,
      scale: scale * 100,
      pixelFormat: gray ? 0x47413820 : 0x41524742,
      colorSpace: gray ? 2 : 1,
      layout: CarLayout.packedLink,
      tlv: _imageTlv(size, size, link: link.toBytes()),
      payload: Uint8List(0),
    );
  }

  static Uint8List _deepmapGray(
    Uint8List pixels,
    int width,
    int height,
    bool opaque,
  ) {
    final compressed = LzfseWriter.compress(pixels);
    final raw = compressed.length + 4 >= pixels.length;
    final length = 12 + (raw ? pixels.length : 4 + compressed.length);
    final out = CarByteSink()
      ..ascii('MLEC')
      ..u32(opaque ? 2 : 0)
      ..u32(11)
      ..u32(16 + length)
      ..u32(1)
      ..u32(2)
      ..u32(length)
      ..u32(0)
      ..ascii('dmp2')
      ..u16(raw ? 0x101 : 0x103)
      ..u16(0x20a)
      ..u16(width)
      ..u16(height);
    if (!raw) out.u32(compressed.length);
    out.bytes(raw ? pixels : compressed);
    return out.toBytes();
  }

  static Uint8List withScale(Uint8List rendition, int scale) {
    final copy = Uint8List.fromList(rendition);
    ByteData.sublistView(copy).setUint32(20, scale * 100, Endian.little);
    return copy;
  }

  static bool isGray(Uint8List bgra) {
    for (var i = 0; i < bgra.length; i += 4) {
      if (bgra[i] != bgra[i + 1] || bgra[i] != bgra[i + 2]) return false;
    }
    return bgra.isNotEmpty;
  }

  static Uint8List _grayRows(
    Uint8List bgra,
    int width,
    int height,
    int stride,
  ) {
    final out = Uint8List(stride * height);
    var src = 0;
    for (var row = 0; row < height; row++) {
      var dest = row * stride;
      for (var x = 0; x < width; x++) {
        out[dest++] = bgra[src];
        out[dest++] = bgra[src + 3];
        src += 4;
      }
    }
    return out;
  }

  static Uint8List _padRows(
    Uint8List bgra,
    int packed,
    int height,
    int stride,
  ) {
    if (stride == packed) return bgra;
    final out = Uint8List(stride * height);
    for (var row = 0; row < height; row++) {
      out.setRange(row * stride, row * stride + packed, bgra, row * packed);
    }
    return out;
  }

  static const _lzfseMinBytes = 4096;
  static const _chunkedMinPixels = 4096;
  static const _threeChunksMinBytes = 20480;
  static const _maxExpandedBytes = 0x40000;

  /// `MLEC` pixel data, compressed the way `actool` picks by size: run lengths
  /// for tiny bitmaps, one LZFSE stream for small ones, and else two or three
  /// `KCBC` chunks of equal height, each its own LZFSE stream, followed by one
  /// with the remaining rows.
  static Uint8List _bitmapPayload(
    Uint8List pixels, {
    required int width,
    required int height,
    required int stride,
    required bool gray,
    required bool opaque,
  }) {
    final opaqueFlag = opaque ? 2 : 0;
    final out = CarByteSink()..ascii('MLEC');
    if (pixels.length < _lzfseMinBytes) {
      final data = _runLengths(
        pixels,
        width: width,
        height: height,
        stride: stride,
        gray: gray,
      );
      return (out
            ..u32(opaqueFlag)
            ..u32(1) // compression: run lengths
            ..u32(data.length)
            ..bytes(data))
          .toBytes();
    }
    if (pixels.length ~/ (gray ? 2 : 4) < _chunkedMinPixels) {
      final data = LzfseWriter.compress(pixels);
      return (out
            ..u32(opaqueFlag)
            ..u32(4) // compression: LZFSE
            ..u32(data.length)
            ..bytes(data))
          .toBytes();
    }
    final parts = pixels.length < _threeChunksMinBytes ? 2 : 3;
    final rowsPerChunk = height < parts ? 1 : height ~/ parts;
    out
      ..u32(opaqueFlag | 1) // bit 0 marks chunks
      ..u32(4)
      ..u32((height + rowsPerChunk - 1) ~/ rowsPerChunk);
    for (var row = 0; row < height; row += rowsPerChunk) {
      final rows = row + rowsPerChunk > height ? height - row : rowsPerChunk;
      final data = LzfseWriter.compress(
        Uint8List.sublistView(pixels, row * stride, (row + rows) * stride),
      );
      // Apple's streaming decoder, which CoreUI uses, fails on large streams
      // that are longer than their data, even on its own.
      if (rows * stride > _maxExpandedBytes && data.length >= rows * stride) {
        return (CarByteSink()
              ..ascii('MLEC')
              ..u32(opaqueFlag)
              ..u32(0) // compression: none
              ..u32(pixels.length)
              ..bytes(pixels))
            .toBytes();
      }
      out
        ..ascii('KCBC')
        ..u32(0)
        ..u32(0)
        ..u32(rows)
        ..u32(data.length)
        ..bytes(data);
    }
    return out.toBytes();
  }

  /// Rows as packets of a pixel count followed by the pixels, or by one pixel
  /// when bit 31 marks a run. A row equal to the one above shares its packets.
  static Uint8List _runLengths(
    Uint8List pixels, {
    required int width,
    required int height,
    required int stride,
    required bool gray,
  }) {
    final size = gray ? 2 : 4;
    final minRun = gray ? 6 : 4;
    final header = CarByteSink()
      ..u32(gray ? 3 : 4)
      ..u32(width)
      ..u32(height);
    final body = CarByteSink();
    final start = 12 + 4 * height;
    var offset = start;
    for (var row = 0; row < height; row++) {
      final line = Uint8List.sublistView(
        pixels,
        row * stride,
        row * stride + width * size,
      );
      bool same(int a, int b) {
        for (var i = 0; i < size; i++) {
          if (line[a * size + i] != line[b * size + i]) return false;
        }
        return true;
      }

      if (row > 0) {
        final above = (row - 1) * stride;
        var repeats = true;
        for (var i = 0; repeats && i < line.length; i++) {
          repeats = line[i] == pixels[above + i];
        }
        if (repeats) {
          header.u32(offset);
          continue;
        }
      }
      offset = start + body.length;
      header.u32(offset);
      var literal = 0;
      void literals(int end) {
        if (end == literal) return;
        body
          ..u32(end - literal)
          ..bytes(Uint8List.sublistView(line, literal * size, end * size));
      }

      for (var x = 0; x < width;) {
        var end = x + 1;
        while (end < width && same(end, x)) {
          end++;
        }
        if (end - x >= minRun) {
          literals(x);
          body
            ..u32(0x80000000 | end - x)
            ..bytes(Uint8List.sublistView(line, x * size, (x + 1) * size));
          literal = end;
        }
        x = end;
      }
      literals(width);
    }
    return (header..bytes(body.toBytes())).toBytes();
  }

  /// A color rendition. [colorSpaceId] is CoreUI's color space number and
  /// [components] include alpha last.
  static Uint8List color({
    required String name,
    required int colorSpaceId,
    required List<double> components,
  }) {
    final payload = CarByteSink()
      ..ascii('RLOC')
      ..u32(1) // version
      ..u32(colorSpaceId)
      ..u32(components.length);
    components.forEach(payload.f64);
    return _rendition(
      name: name,
      flags: 0,
      width: 0,
      height: 0,
      scale: 0,
      pixelFormat: 0,
      colorSpace: 0,
      layout: CarLayout.color,
      tlv: _plainTlv(),
      payload: payload.toBytes(),
    );
  }

  /// A multi-sized image (app icon) rendition listing the pixel sizes of its
  /// icon images; each size is `(width, height, dimension2 index)`.
  static Uint8List multisizedImage({
    required String name,
    required List<(int, int, int)> sizes,
  }) {
    final payload = CarByteSink()
      ..ascii('SISM')
      ..u32(1)
      ..u32(sizes.length);
    for (final (width, height, index) in sizes) {
      payload
        ..u32(width)
        ..u32(height)
        ..u16(index)
        ..u16(0);
    }
    return _rendition(
      name: name,
      flags: 0,
      width: 0,
      height: 0,
      scale: 0,
      pixelFormat: 0,
      colorSpace: 0,
      layout: CarLayout.multisizedImage,
      tlv: _plainTlv(),
      payload: payload.toBytes(),
    );
  }

  /// CSI header flags of an image set bitmap, as `actool` writes them:
  /// bit 2 marks a bitmap rasterized from a vector, bits 3-4 hold the
  /// template rendering mode (0 original, 1 template, 2 automatic) and
  /// bit 8 marks a set that preserves its vector representation.
  static int imageFlags({
    bool fromVector = false,
    int renderingMode = 2,
    bool preservesVector = false,
  }) =>
      (fromVector ? 0x4 : 0) |
      renderingMode << 3 |
      (preservesVector ? 0x100 : 0);

  /// The vector copy of an SVG or PDF image (`actool` layout 9): pixel
  /// format `SVG ` or `PDF `, no size or scale, and the document bytes
  /// unchanged in a `DWAR` payload.
  static Uint8List vector({
    required String name,
    required bool pdf,
    required Uint8List document,
  }) => _rendition(
    name: name,
    flags: 0x4,
    width: 0,
    height: 0,
    scale: 0,
    pixelFormat: pdf ? 0x50444620 : 0x53564720, // 'PDF ' / 'SVG '
    colorSpace: 0,
    layout: CarLayout.vector,
    tlv:
        (CarByteSink()
              ..u32(0x3EC)
              ..u32(8)
              ..u32(0)
              ..f32(1)
              ..u32(0x3EE)
              ..u32(4)
              ..u32(1))
            .toBytes(),
    payload:
        (CarByteSink()
              ..ascii('DWAR')
              ..u32(0)
              ..u32(document.length)
              ..bytes(document))
            .toBytes(),
  );

  static Uint8List _plainTlv() =>
      (CarByteSink()
            ..u32(0x3EC)
            ..u32(8)
            ..u32(0)
            ..u32(0)
            ..u32(0x3EE)
            ..u32(4)
            ..u32(1))
          .toBytes();

  static Uint8List _rendition({
    required String name,
    required int flags,
    required int width,
    required int height,
    required int scale,
    required int pixelFormat,
    required int colorSpace,
    required int layout,
    required Uint8List tlv,
    required Uint8List payload,
  }) {
    final nameBytes = Uint8List(128);
    final encoded = _utf8(name);
    nameBytes.setRange(0, encoded.length.clamp(0, 127), encoded);
    final out = CarByteSink()
      ..ascii('ISTC')
      ..u32(1) // version
      ..u32(flags)
      ..u32(width)
      ..u32(height)
      ..u32(scale)
      ..u32(pixelFormat)
      ..u32(colorSpace)
      ..u32(0) // modification time
      ..u16(layout)
      ..u16(0)
      ..bytes(nameBytes)
      ..u32(tlv.length)
      ..u32(1) // bitmap count
      ..u32(0) // reserved
      ..u32(payload.length);
    assert(out.length == _headerSize, 'CSI header must be 184 bytes');
    out
      ..bytes(tlv)
      ..bytes(payload);
    return out.toBytes();
  }

  static Uint8List _utf8(String value) {
    final units = <int>[];
    for (final rune in value.runes) {
      if (rune < 0x80) {
        units.add(rune);
      } else if (rune < 0x800) {
        units.addAll([0xC0 | rune >> 6, 0x80 | rune & 0x3F]);
      } else if (rune < 0x10000) {
        units.addAll([
          0xE0 | rune >> 12,
          0x80 | rune >> 6 & 0x3F,
          0x80 | rune & 0x3F,
        ]);
      } else {
        units.addAll([
          0xF0 | rune >> 18,
          0x80 | rune >> 12 & 0x3F,
          0x80 | rune >> 6 & 0x3F,
          0x80 | rune & 0x3F,
        ]);
      }
    }
    return Uint8List.fromList(units);
  }
}

/// Little-endian byte sink.
@internal
final class CarByteSink {
  final BytesBuilder _builder = BytesBuilder();
  final ByteData _scratch = ByteData(8);

  int get length => _builder.length;

  void u16(int value) {
    _scratch.setUint16(0, value, Endian.little);
    _builder.add(_scratch.buffer.asUint8List(0, 2));
  }

  void u32(int value) {
    _scratch.setUint32(0, value, Endian.little);
    _builder.add(_scratch.buffer.asUint8List(0, 4));
  }

  void f32(double value) {
    _scratch.setFloat32(0, value, Endian.little);
    _builder.add(_scratch.buffer.asUint8List(0, 4));
  }

  void f64(double value) {
    _scratch.setFloat64(0, value, Endian.little);
    _builder.add(_scratch.buffer.asUint8List(0, 8));
  }

  void ascii(String value) => _builder.add(value.codeUnits);

  void bytes(List<int> value) => _builder.add(value);

  Uint8List toBytes() => _builder.toBytes();
}
