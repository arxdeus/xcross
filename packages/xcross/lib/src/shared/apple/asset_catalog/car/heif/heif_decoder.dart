// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/color_profile.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/av1_decoder.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/heif_color.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/hevc_decoder.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/yuv_image.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/heif/yuv_to_rgb.dart';

/// Decodes one HEVC item: (parameter sets, sample, NAL length size).
@internal
typedef HevcDecodeFn =
    YuvImage Function(
      List<Uint8List> parameterSets,
      Uint8List sample,
      int nalLengthSize,
    );

/// Decodes one AV1 item: (configOBUs, sample).
@internal
typedef Av1DecodeFn = YuvImage Function(Uint8List configObus, Uint8List sample);

/// Decodes the primary image of a HEIF file: HEIC (HEVC) and AVIF (AV1),
/// including grid images, alpha auxiliary images, `irot`/`imir`/`clap`
/// transforms and `colr`/bitstream YCbCr matrices.
@internal
abstract final class HeifDecoder {
  /// Whether [bytes] start with an ISOBMFF `ftyp` box (content sniffing for
  /// HEIC/HEIF/AVIF regardless of the file extension).
  static bool sniff(Uint8List bytes) =>
      bytes.length >= 12 &&
      bytes[4] == 0x66 &&
      bytes[5] == 0x74 &&
      bytes[6] == 0x79 &&
      bytes[7] == 0x70;

  /// Throws a [FormatException] whose message starts with [path].
  static BitmapSource decode(Uint8List bytes, String path) => decodeWith(
    bytes,
    path,
    hevc: (ps, sample, n) => HevcDecoder.decode(ps, sample, nalLengthSize: n),
    av1: Av1Decoder.decode,
  );

  /// [decode] with injectable codecs, for tests.
  @visibleForTesting
  static BitmapSource decodeWith(
    Uint8List bytes,
    String path, {
    required HevcDecodeFn hevc,
    required Av1DecodeFn av1,
  }) {
    try {
      final file = HeifFile.parse(bytes);
      return HeifRenderer(file, hevc, av1).renderPrimary();
    } on FormatException catch (e) {
      throw FormatException('$path: ${e.message}');
      // The codec stubs and typed-data views signal with errors.
      // ignore: avoid_catching_errors
    } on UnimplementedError catch (e) {
      throw FormatException(
        '$path: unsupported HEIF image: ${e.message ?? 'codec not available'}',
      );
      // ignore: avoid_catching_errors
    } on RangeError {
      throw FormatException('$path: truncated or corrupt HEIF file');
      // Anything else a corrupt file trips in the parsers or codecs
      // (StateError, ArgumentError, TypeError, ...), but not running out
      // of memory, is reported the same way.
      // ignore: avoid_catching_errors
    } on Error catch (e) {
      if (e is OutOfMemoryError) rethrow;
      throw FormatException('$path: corrupt HEIF file ($e)');
    }
  }
}

// ---------------------------------------------------------------------------
// Container model.

@internal
sealed class HeifProperty {
  const HeifProperty();
}

@internal
final class HvcCProperty extends HeifProperty {
  const HvcCProperty(this.nalLengthSize, this.parameterSets);
  final int nalLengthSize;
  final List<Uint8List> parameterSets;
}

@internal
final class Av1CProperty extends HeifProperty {
  const Av1CProperty(this.configObus);
  final Uint8List configObus;
}

@internal
final class IspeProperty extends HeifProperty {
  const IspeProperty(this.width, this.height);
  final int width;
  final int height;
}

@internal
final class ColrNclxProperty extends HeifProperty {
  const ColrNclxProperty(
    this.primaries,
    this.transfer,
    this.matrix,
    this.fullRange,
  );
  final int primaries;
  final int transfer;
  final int matrix;
  final bool fullRange;
}

/// Rotation anticlockwise by `quarterTurns * 90` degrees.
@internal
final class IrotProperty extends HeifProperty {
  const IrotProperty(this.quarterTurns);
  final int quarterTurns;
}

/// [horizontalAxis] true: mirror top/bottom (imir mode 0, per ISO/IEC
/// 23008-12:2022, libavif and ffmpeg); false: mirror left/right (mode 1).
@internal
final class ImirProperty extends HeifProperty {
  const ImirProperty({required this.horizontalAxis});
  final bool horizontalAxis;
}

@internal
final class ClapProperty extends HeifProperty {
  const ClapProperty(
    this.width,
    this.height,
    this.horizOffset,
    this.vertOffset,
  );
  final double width;
  final double height;
  final double horizOffset;
  final double vertOffset;

  /// (left, top, width, height) within an image of the given size.
  (int, int, int, int) rect(int imageWidth, int imageHeight) {
    final w = width.round().clamp(1, imageWidth);
    final h = height.round().clamp(1, imageHeight);
    final left = (horizOffset + (imageWidth - 1) / 2 - (w - 1) / 2)
        .round()
        .clamp(0, imageWidth - w);
    final top = (vertOffset + (imageHeight - 1) / 2 - (h - 1) / 2)
        .round()
        .clamp(0, imageHeight - h);
    return (left, top, w, h);
  }
}

@internal
final class AuxCProperty extends HeifProperty {
  const AuxCProperty(this.auxType);
  final String auxType;
}

/// A `colr` box carrying an ICC profile (`prof` or `rICC`), as iPhone
/// photos (Display P3) have.
@internal
final class ColrIccProperty extends HeifProperty {
  const ColrIccProperty(this.icc);
  final Uint8List icc;
}

@internal
final class OtherProperty extends HeifProperty {
  const OtherProperty(this.type);
  final String type;
}

@internal
final class HeifExtent {
  const HeifExtent(this.offset, this.length);
  final int offset;

  /// 0 means "to the end of the source".
  final int length;
}

@internal
final class HeifItem {
  HeifItem(this.id);
  final int id;
  String type = '';
  bool hidden = false;
  int constructionMethod = 0;
  int baseOffset = 0;
  final List<HeifExtent> extents = [];
  final List<HeifProperty> properties = [];

  /// Outgoing references by type, in order (`dimg`, `auxl`, `thmb`, ...).
  final Map<String, List<int>> refs = {};

  T? property<T extends HeifProperty>() {
    for (final p in properties) {
      if (p is T) return p;
    }
    return null;
  }
}

/// A parsed HEIF/AVIF container (the `meta` box contents).
@internal
final class HeifFile {
  HeifFile._(this.bytes);

  final Uint8List bytes;
  Uint8List idat = Uint8List(0);
  int primaryId = 0;
  final Map<int, HeifItem> items = {};

  HeifItem _item(int id) => items.putIfAbsent(id, () => HeifItem(id));

  HeifItem get primary {
    final item = items[primaryId];
    if (item == null) {
      throw FormatException('primary item $primaryId not found');
    }
    return item;
  }

  static HeifFile parse(Uint8List bytes) {
    final file = HeifFile._(bytes);
    final top = HeifReader(bytes, 0, bytes.length);
    var sawFtyp = false;
    var sawMeta = false;
    while (top.remaining >= 8) {
      final box = top.box();
      if (!sawFtyp) {
        if (box.type != 'ftyp') {
          throw const FormatException('not a HEIF file (missing ftyp box)');
        }
        _checkBrands(box.body);
        sawFtyp = true;
      }
      if (box.type == 'meta') {
        file._parseMeta(box.body);
        sawMeta = true;
      }
    }
    if (!sawFtyp) {
      throw const FormatException('not a HEIF file (missing ftyp box)');
    }
    if (!sawMeta) throw const FormatException('HEIF file has no meta box');
    return file;
  }

  static const _brands = {
    'heic', 'heix', 'heim', 'heis', 'hevc', 'hevx', 'mif1', 'mif2', //
    'msf1', 'avif', 'avis', 'avio', 'miaf',
  };

  static void _checkBrands(HeifReader r) {
    final brands = <String>[];
    while (r.remaining >= 4) {
      brands.add(r.fourCc());
    }
    if (!brands.any(_brands.contains)) {
      throw FormatException(
        'unsupported ISOBMFF file brand "${brands.firstOrNull ?? ''}", '
        'expected HEIF/HEIC/AVIF',
      );
    }
  }

  void _parseMeta(HeifReader r) {
    r.fullBox();
    HeifReader? iinf;
    HeifReader? iloc;
    HeifReader? iref;
    HeifReader? iprp;
    String? handler;
    var hasPitm = false;
    while (r.remaining >= 8) {
      final box = r.box();
      final b = box.body;
      switch (box.type) {
        case 'hdlr':
          b
            ..fullBox()
            ..u32();
          handler = b.fourCc();
        case 'pitm':
          final (v, _) = b.fullBox();
          primaryId = v == 0 ? b.u16() : b.u32();
          hasPitm = true;
        case 'idat':
          idat = b.rest();
        case 'iinf':
          iinf = b;
        case 'iloc':
          iloc = b;
        case 'iref':
          iref = b;
        case 'iprp':
          iprp = b;
      }
    }
    if (handler != 'pict') {
      throw FormatException('unsupported HEIF handler "${handler ?? 'none'}"');
    }
    if (!hasPitm) throw const FormatException('HEIF file has no primary item');
    if (iinf != null) _parseIinf(iinf);
    if (iloc != null) _parseIloc(iloc);
    if (iref != null) _parseIref(iref);
    if (iprp != null) _parseIprp(iprp);
  }

  void _parseIinf(HeifReader r) {
    final (v, _) = r.fullBox();
    final count = v == 0 ? r.u16() : r.u32();
    for (var i = 0; i < count && r.remaining >= 8; i++) {
      final box = r.box();
      if (box.type != 'infe') continue;
      final b = box.body;
      final (ver, flags) = b.fullBox();
      if (ver < 2) continue;
      final item = _item(ver == 2 ? b.u16() : b.u32())..hidden = flags & 1 != 0;
      b.u16(); // protection index
      item.type = b.fourCc();
    }
  }

  void _parseIloc(HeifReader r) {
    final (v, _) = r.fullBox();
    final a = r.u8();
    final offsetSize = a >> 4;
    final lengthSize = a & 15;
    final c = r.u8();
    final baseOffsetSize = c >> 4;
    final indexSize = v == 1 || v == 2 ? c & 15 : 0;
    final count = v < 2 ? r.u16() : r.u32();
    for (var i = 0; i < count; i++) {
      final item = _item(v < 2 ? r.u16() : r.u32());
      if (v == 1 || v == 2) item.constructionMethod = r.u16() & 15;
      r.u16(); // data reference index
      item.baseOffset = r.uN(baseOffsetSize);
      final extents = r.u16();
      item.extents.clear();
      for (var e = 0; e < extents; e++) {
        r.uN(indexSize);
        final offset = r.uN(offsetSize);
        final length = r.uN(lengthSize);
        item.extents.add(HeifExtent(offset, length));
      }
    }
  }

  void _parseIref(HeifReader r) {
    final (v, _) = r.fullBox();
    while (r.remaining >= 8) {
      final box = r.box();
      final b = box.body;
      final from = v == 0 ? b.u16() : b.u32();
      final n = b.u16();
      final list = _item(from).refs.putIfAbsent(box.type, () => []);
      for (var i = 0; i < n; i++) {
        list.add(v == 0 ? b.u16() : b.u32());
      }
    }
  }

  void _parseIprp(HeifReader r) {
    final props = <HeifProperty>[];
    final assoc = <HeifReader>[];
    while (r.remaining >= 8) {
      final box = r.box();
      if (box.type == 'ipco') {
        final b = box.body;
        while (b.remaining >= 8) {
          final p = b.box();
          props.add(_parseProperty(p.type, p.body));
        }
      } else if (box.type == 'ipma') {
        assoc.add(box.body);
      }
    }
    for (final b in assoc) {
      final (v, flags) = b.fullBox();
      final count = b.u32();
      for (var i = 0; i < count; i++) {
        final item = _item(v < 1 ? b.u16() : b.u32());
        final n = b.u8();
        for (var j = 0; j < n; j++) {
          final index = flags & 1 != 0 ? b.u16() & 0x7fff : b.u8() & 0x7f;
          if (index == 0) continue;
          if (index > props.length) {
            throw FormatException('property index $index out of range');
          }
          item.properties.add(props[index - 1]);
        }
      }
    }
  }

  static HeifProperty _parseProperty(String type, HeifReader b) {
    switch (type) {
      case 'hvcC':
        b.skip(21);
        final nalLengthSize = (b.u8() & 3) + 1;
        final arrays = b.u8();
        final sets = <Uint8List>[];
        for (var i = 0; i < arrays; i++) {
          b.u8();
          final n = b.u16();
          for (var j = 0; j < n; j++) {
            sets.add(b.bytes(b.u16()));
          }
        }
        return HvcCProperty(nalLengthSize, sets);
      case 'av1C':
        b.skip(4);
        return Av1CProperty(b.rest());
      case 'ispe':
        b.fullBox();
        return IspeProperty(b.u32(), b.u32());
      case 'colr':
        final colrType = b.fourCc();
        if (colrType == 'prof' || colrType == 'rICC') {
          return ColrIccProperty(b.rest());
        }
        if (colrType != 'nclx') return const OtherProperty('colr');
        final primaries = b.u16();
        final transfer = b.u16();
        final matrix = b.u16();
        return ColrNclxProperty(
          primaries,
          transfer,
          matrix,
          b.u8() & 0x80 != 0,
        );
      case 'irot':
        return IrotProperty(b.u8() & 3);
      case 'imir':
        return ImirProperty(horizontalAxis: b.u8() & 1 == 0);
      case 'clap':
        double frac() {
          final n = b.s32();
          final d = b.s32();
          if (d == 0) throw const FormatException('invalid clap box');
          return n / d;
        }
        return ClapProperty(frac(), frac(), frac(), frac());
      case 'auxC':
        b.fullBox();
        final raw = b.rest();
        final end = raw.indexOf(0);
        return AuxCProperty(latin1.decode(end < 0 ? raw : raw.sublist(0, end)));
      default:
        return OtherProperty(type);
    }
  }

  /// The concatenated extents of [item].
  Uint8List itemData(HeifItem item) {
    final Uint8List source;
    switch (item.constructionMethod) {
      case 0:
        source = bytes;
      case 1:
        source = idat;
      default:
        throw FormatException(
          'unsupported iloc construction method ${item.constructionMethod}',
        );
    }
    if (item.extents.isEmpty) {
      throw FormatException('item ${item.id} has no data');
    }
    final builder = BytesBuilder(copy: false);
    for (final e in item.extents) {
      final start = item.baseOffset + e.offset;
      final end = e.length == 0 ? source.length : start + e.length;
      if (start < 0 || end > source.length || start > end) {
        throw FormatException('item ${item.id} data is out of bounds');
      }
      builder.add(Uint8List.sublistView(source, start, end));
    }
    return builder.takeBytes();
  }
}

@internal
final class HeifBox {
  HeifBox(this.type, this.body);
  final String type;
  final HeifReader body;
}

@internal
final class HeifReader {
  HeifReader(this.data, this.pos, this.end) : view = ByteData.sublistView(data);

  final Uint8List data;
  final ByteData view;
  int pos;
  final int end;

  int get remaining => end - pos;

  void _need(int n) {
    if (n < 0 || pos + n > end) {
      throw const FormatException('truncated or corrupt HEIF box');
    }
  }

  int u8() {
    _need(1);
    return data[pos++];
  }

  int u16() {
    _need(2);
    final v = view.getUint16(pos);
    pos += 2;
    return v;
  }

  int u32() {
    _need(4);
    final v = view.getUint32(pos);
    pos += 4;
    return v;
  }

  int s32() {
    _need(4);
    final v = view.getInt32(pos);
    pos += 4;
    return v;
  }

  int u64() => u32() * 0x100000000 + u32();

  int uN(int size) => switch (size) {
    0 => 0,
    4 => u32(),
    8 => u64(),
    _ => throw FormatException('unsupported iloc field size $size'),
  };

  void skip(int n) {
    _need(n);
    pos += n;
  }

  Uint8List bytes(int n) {
    _need(n);
    final out = Uint8List.sublistView(data, pos, pos + n);
    pos += n;
    return out;
  }

  Uint8List rest() => bytes(remaining);

  String fourCc() => latin1.decode(bytes(4));

  (int, int) fullBox() {
    final v = u32();
    return (v >>> 24, v & 0xffffff);
  }

  HeifBox box() {
    final start = pos;
    var size = u32();
    final type = fourCc();
    if (size == 1) {
      size = u64();
    } else if (size == 0) {
      size = end - start;
    }
    final bodyStart = pos;
    final boxEnd = start + size;
    if (boxEnd < bodyStart || boxEnd > end) {
      throw FormatException('box "$type" overflows its container');
    }
    pos = boxEnd;
    return HeifBox(type, HeifReader(data, bodyStart, boxEnd));
  }
}

// ---------------------------------------------------------------------------
// Rendering.

const _alphaTypes = {
  'urn:mpeg:mpegB:cicp:systems:auxiliary:alpha',
  'urn:mpeg:hevc:2015:auxid:1',
};

@internal
final class HeifRenderer {
  HeifRenderer(this.file, this.hevc, this.av1);

  final HeifFile file;
  final HevcDecodeFn hevc;
  final Av1DecodeFn av1;

  BitmapSource renderPrimary() => _toBitmap(_renderColor(file.primary, 0));

  /// Renders [item] with its alpha auxiliary image (if any) as RGBA, not
  /// premultiplied.
  Raster _renderColor(HeifItem item, int depth) {
    if (depth > 8) {
      throw const FormatException('HEIF derivation chain is too deep');
    }
    if (item.type == 'tmap') {
      // Gain-map derived image: render the SDR base image (first dimg).
      final refs = item.refs['dimg'];
      if (refs == null || refs.isEmpty) {
        throw const FormatException('tmap item has no base image');
      }
      return _applyTransforms(item, _renderColor(_ref(refs.first), depth + 1));
    }
    final color = _render(item, alpha: false, depth: depth);
    if (color.channels == 4) return color;
    HeifItem? alphaItem;
    for (final aux in file.items.values) {
      final auxl = aux.refs['auxl'];
      if (auxl == null || !auxl.contains(item.id)) continue;
      final auxC = aux.property<AuxCProperty>();
      if (auxC == null || !_alphaTypes.contains(auxC.auxType)) continue;
      alphaItem = aux;
      break;
    }
    Raster? alpha;
    if (alphaItem != null) {
      alpha = _render(alphaItem, alpha: true, depth: depth);
      if (alpha.width != color.width || alpha.height != color.height) {
        alpha = _resize(alpha, color.width, color.height);
      }
    }
    final premultiplied =
        alphaItem != null &&
        (item.refs['prem']?.contains(alphaItem.id) ?? false);
    final n = color.width * color.height;
    final out = Raster(color.width, color.height, 4);
    final c = color.data;
    final o = out.data;
    for (var i = 0; i < n; i++) {
      final a = alpha == null ? 255 : alpha.data[i];
      for (var k = 0; k < 3; k++) {
        final v = c[i * 3 + k];
        o[i * 4 + k] = !premultiplied || a == 255
            ? v
            : a == 0
            ? 0
            : (v * 255 + (a >> 1)) ~/ a > 255
            ? 255
            : (v * 255 + (a >> 1)) ~/ a;
      }
      o[i * 4 + 3] = a;
    }
    return out;
  }

  /// `iovl`: layers composited source-over in reference order onto a
  /// canvas filled with the (16-bit RGBA) fill colour.
  Raster _renderOverlay(HeifItem item, int depth) {
    final data = file.itemData(item);
    final r = HeifReader(data, 0, data.length)..u8();
    final wide = r.u8() & 1 != 0;
    final fill = [for (var i = 0; i < 4; i++) (r.u16() * 255 + 32767) ~/ 65535];
    final width = wide ? r.u32() : r.u16();
    final height = wide ? r.u32() : r.u16();
    _checkSize(width, height, 'overlay');
    final out = Raster(width, height, 4);
    final o = out.data;
    for (var i = 0; i < width * height; i++) {
      o.setRange(i * 4, i * 4 + 4, fill);
    }
    for (final id in item.refs['dimg'] ?? const <int>[]) {
      final dx = wide ? r.s32() : r.u16().toSigned(16);
      final dy = wide ? r.s32() : r.u16().toSigned(16);
      final layer = _renderColor(_ref(id), depth + 1);
      final l = layer.data;
      for (var y = 0; y < layer.height; y++) {
        final ty = y + dy;
        if (ty < 0 || ty >= height) continue;
        for (var x = 0; x < layer.width; x++) {
          final tx = x + dx;
          if (tx < 0 || tx >= width) continue;
          final s = (y * layer.width + x) * 4;
          final d = (ty * width + tx) * 4;
          final sa = l[s + 3];
          if (sa == 255) {
            o.setRange(d, d + 4, l, s);
            continue;
          }
          if (sa == 0) continue;
          // Source-over on straight alpha.
          final da = o[d + 3];
          final outA = sa * 255 + da * (255 - sa); // scaled by 255
          if (outA == 0) continue;
          for (var k = 0; k < 3; k++) {
            final v =
                (l[s + k] * sa * 255 + o[d + k] * da * (255 - sa)) ~/ outA;
            o[d + k] = v;
          }
          o[d + 3] = (outA + 127) ~/ 255;
        }
      }
    }
    return out;
  }

  /// [visible] is the part of the picture a grid shows, when smaller.
  Raster _render(
    HeifItem item, {
    required bool alpha,
    required int depth,
    (int, int)? visible,
  }) {
    if (depth > 8) {
      throw const FormatException('HEIF derivation chain is too deep');
    }
    Raster raster;
    switch (item.type) {
      case 'hvc1' || 'av01':
        final yuv = _decodeCoded(item);
        final colr = item.property<ColrNclxProperty>();
        final icc = alpha ? null : item.property<ColrIccProperty>();
        final profile = icc == null ? null : ColorProfile.parse(icc.icc, '');
        raster = alpha
            ? YuvConverter.toAlpha(yuv, fullRange: colr?.fullRange)
            : YuvConverter.toRgb(
                yuv,
                matrix: colr?.matrix,
                fullRange: colr?.fullRange,
                // An ICC profile describes the primaries itself.
                transform: profile != null
                    ? null
                    : HeifColorTransform.of(
                        colr?.primaries ?? yuv.colorInfo.colourPrimaries,
                        colr?.transfer ?? yuv.colorInfo.transferCharacteristics,
                      ),
                visibleWidth: visible?.$1,
                visibleHeight: visible?.$2,
                unclipped: profile?.convertInto,
              );
      case 'iovl' || 'tmap' when !alpha:
        raster = item.type == 'iovl'
            ? _renderOverlay(item, depth)
            : _renderColor(item, depth);
        if (item.type == 'tmap') return raster;
      case 'grid':
        raster = _renderGrid(item, alpha: alpha, depth: depth);
      case 'iden':
        final refs = item.refs['dimg'];
        if (refs == null || refs.isEmpty) {
          throw const FormatException('iden item has no source');
        }
        raster = _render(_ref(refs.first), alpha: alpha, depth: depth + 1);
      case '':
        throw FormatException('item ${item.id} has no item info');
      default:
        throw FormatException('unsupported HEIF item type "${item.type}"');
    }
    return _applyTransforms(item, raster);
  }

  HeifItem _ref(int id) {
    final item = file.items[id];
    if (item == null) throw FormatException('referenced item $id not found');
    return item;
  }

  /// Largest side and pixel count decoded: bigger images would need
  /// gigabytes (RGBA plus YUV planes) and are no asset catalog image.
  static const maxSide = 16384;
  static const maxPixels = 64 << 20;

  static void _checkSize(int width, int height, String what) {
    if (width <= 0 || height <= 0) {
      throw FormatException('invalid $what size ${width}x$height');
    }
    if (width > maxSide || height > maxSide || width * height > maxPixels) {
      throw FormatException('$what ${width}x$height is too large');
    }
  }

  YuvImage _decodeCoded(HeifItem item) {
    final ispe = item.property<IspeProperty>();
    if (ispe != null) _checkSize(ispe.width, ispe.height, 'image');
    final data = file.itemData(item);
    final YuvImage yuv;
    if (item.type == 'hvc1') {
      final cfg = item.property<HvcCProperty>();
      if (cfg == null) {
        throw FormatException('HEVC item ${item.id} has no hvcC');
      }
      yuv = hevc(cfg.parameterSets, data, cfg.nalLengthSize);
    } else {
      final cfg = item.property<Av1CProperty>();
      yuv = av1(cfg?.configObus ?? Uint8List(0), data);
    }
    _checkSize(yuv.width, yuv.height, 'decoded image');
    final n = yuv.width * yuv.height;
    if (yuv.width <= 0 || yuv.height <= 0 || yuv.y.length < n) {
      throw FormatException('item ${item.id} decoded to an invalid picture');
    }
    return yuv;
  }

  Raster _renderGrid(HeifItem item, {required bool alpha, required int depth}) {
    final r = HeifReader(file.itemData(item), 0, file.itemData(item).length);
    r.u8(); // version
    final flags = r.u8();
    final rows = r.u8() + 1;
    final cols = r.u8() + 1;
    final width = flags & 1 != 0 ? r.u32() : r.u16();
    final height = flags & 1 != 0 ? r.u32() : r.u16();
    final tiles = item.refs['dimg'] ?? const [];
    if (tiles.length != rows * cols) {
      throw FormatException(
        'grid has ${tiles.length} tiles, expected ${rows * cols}',
      );
    }
    _checkSize(width, height, 'grid');
    Raster? out;
    var y0 = 0;
    for (var row = 0; row < rows; row++) {
      var x0 = 0;
      var rowHeight = 0;
      for (var col = 0; col < cols; col++) {
        final tile = _render(
          _ref(tiles[row * cols + col]),
          alpha: alpha,
          depth: depth + 1,
          visible: (width - x0, height - y0),
        );
        out ??= Raster(width, height, tile.channels);
        if (tile.channels != out.channels) {
          throw const FormatException('grid tiles disagree');
        }
        final ch = out.channels;
        for (var y = 0; y < tile.height && y0 + y < height; y++) {
          final n = (tile.width < width - x0 ? tile.width : width - x0) * ch;
          if (n <= 0) break;
          final src = y * tile.width * ch;
          final dst = ((y0 + y) * width + x0) * ch;
          out.data.setRange(dst, dst + n, tile.data, src);
        }
        x0 += tile.width;
        if (tile.height > rowHeight) rowHeight = tile.height;
      }
      y0 += rowHeight;
    }
    return out!;
  }

  static Raster _applyTransforms(HeifItem item, Raster raster) {
    var r = raster;
    for (final p in item.properties) {
      switch (p) {
        case ClapProperty():
          final (left, top, w, h) = p.rect(r.width, r.height);
          r = _crop(r, left, top, w, h);
        case IrotProperty():
          for (var i = 0; i < p.quarterTurns; i++) {
            r = _rotateCcw(r);
          }
        case ImirProperty():
          r = _mirror(r, horizontalAxis: p.horizontalAxis);
        default:
      }
    }
    return r;
  }

  static Raster _crop(Raster r, int left, int top, int w, int h) {
    if (left == 0 && top == 0 && w == r.width && h == r.height) return r;
    final ch = r.channels;
    final out = Raster(w, h, ch);
    for (var y = 0; y < h; y++) {
      final src = ((top + y) * r.width + left) * ch;
      out.data.setRange(y * w * ch, (y + 1) * w * ch, r.data, src);
    }
    return out;
  }

  static Raster _rotateCcw(Raster r) {
    final ch = r.channels;
    final w = r.height;
    final h = r.width;
    final out = Raster(w, h, ch);
    // Destination (x, y) comes from source (w - 1 - y... ) = (r.width-1-y, x).
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final src = (x * r.width + (r.width - 1 - y)) * ch;
        final dst = (y * w + x) * ch;
        for (var c = 0; c < ch; c++) {
          out.data[dst + c] = r.data[src + c];
        }
      }
    }
    return out;
  }

  static Raster _mirror(Raster r, {required bool horizontalAxis}) {
    final ch = r.channels;
    final w = r.width;
    final h = r.height;
    final out = Raster(w, h, ch);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final sx = horizontalAxis ? x : w - 1 - x;
        final sy = horizontalAxis ? h - 1 - y : y;
        final src = (sy * w + sx) * ch;
        final dst = (y * w + x) * ch;
        for (var c = 0; c < ch; c++) {
          out.data[dst + c] = r.data[src + c];
        }
      }
    }
    return out;
  }

  static Raster _resize(Raster r, int w, int h) {
    final out = Raster(w, h, r.channels);
    for (var y = 0; y < h; y++) {
      final sy = y * r.height ~/ h;
      for (var x = 0; x < w; x++) {
        final sx = x * r.width ~/ w;
        for (var c = 0; c < r.channels; c++) {
          out.data[(y * w + x) * r.channels + c] =
              r.data[(sy * r.width + sx) * r.channels + c];
        }
      }
    }
    return out;
  }

  static BitmapSource _toBitmap(Raster color) {
    final n = color.width * color.height;
    final out = Uint8List(n * 4);
    final c = color.data;
    var opaque = true;
    for (var i = 0; i < n; i++) {
      final o = i * 4;
      final a = c[o + 3];
      if (a == 255) {
        out[o] = c[o + 2];
        out[o + 1] = c[o + 1];
        out[o + 2] = c[o];
      } else {
        opaque = false;
        out[o] = (c[o + 2] * a + 127) ~/ 255;
        out[o + 1] = (c[o + 1] * a + 127) ~/ 255;
        out[o + 2] = (c[o] * a + 127) ~/ 255;
      }
      out[o + 3] = a;
    }
    return BitmapSource(
      width: color.width,
      height: color.height,
      opaque: opaque,
      bgra: out,
    );
  }
}
