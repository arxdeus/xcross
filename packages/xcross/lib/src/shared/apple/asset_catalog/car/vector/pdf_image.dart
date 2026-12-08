// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/pdf_objects.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/pdf_renderer.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_image.dart';

/// Largest page side, in points and in rendered pixels.
@internal
const pdfMaxSide = 16384;

/// Largest rendered pixel count.
@internal
const pdfMaxPixels = 64 << 20;

/// The first page of a PDF rendered through VectorCanvas.
@internal
final class PdfImage implements VectorImage {
  PdfImage._(
    this._doc,
    this._content,
    this._resources,
    this._pageToPoints,
    this.width,
    this.height,
  );

  /// Parses [bytes] of the file [path]. Throws a [FormatException] whose
  /// message starts with [path] when the document can't be used at all.
  /// Features it skips (text, blend modes, ...) are reported once each through
  /// [onWarning], naming [path] and the feature.
  static PdfImage parse(
    Uint8List bytes,
    String path, {
    void Function(String warning)? onWarning,
  }) => _guard(path, () => _parse(bytes, path, onWarning));

  /// Turns any non-[FormatException] failure on untrusted data (range
  /// errors on truncated data, stack overflow, ...) into one naming [path].
  static T _guard<T>(String path, T Function() body) {
    try {
      return body();
    } on FormatException {
      rethrow;
      // ignore: avoid_catching_errors
    } on OutOfMemoryError {
      rethrow;
    } on Object catch (e) {
      throw FormatException('$path: corrupt PDF file ($e)');
    }
  }

  static PdfImage _parse(
    Uint8List bytes,
    String path,
    void Function(String warning)? onWarning,
  ) {
    final doc = PdfDocument.open(bytes, path);
    final root = doc.dict(doc.trailer['Root']);
    final page = _firstPage(doc, doc.dict(root?['Pages']), {}, 0);
    if (page == null) {
      throw FormatException('$path: the PDF has no pages');
    }
    final (pageDict, inherited) = page;
    Object? attr(String key) => pageDict[key] ?? inherited[key];

    final media = _box(doc, attr('MediaBox'));
    final crop = _box(doc, attr('CropBox'));
    var box = media ?? crop;
    if (box == null) {
      throw FormatException('$path: the first page has no MediaBox');
    }
    if (media != null && crop != null) {
      final x0 = crop[0] > media[0] ? crop[0] : media[0];
      final y0 = crop[1] > media[1] ? crop[1] : media[1];
      final x1 = crop[2] < media[2] ? crop[2] : media[2];
      final y1 = crop[3] < media[3] ? crop[3] : media[3];
      if (x1 > x0 && y1 > y0) box = [x0, y0, x1, y1];
    }
    final w = box[2] - box[0];
    final h = box[3] - box[1];
    if (!(w > 0 && h > 0)) {
      throw FormatException('$path: the first page has an empty size');
    }
    if (!(w <= pdfMaxSide && h <= pdfMaxSide)) {
      throw FormatException(
        '$path: the page is too large (${w.round()} x ${h.round()} pt, '
        'at most $pdfMaxSide)',
      );
    }
    final rotate =
        (((doc.number(attr('Rotate')) ?? 0) / 90).round() % 4 + 4) % 4;
    final unrotated = Affine(1, 0, 0, -1, -box[0], box[3]);
    final rot = switch (rotate) {
      1 => Affine(0, 1, -1, 0, h, 0),
      2 => Affine(-1, 0, 0, -1, w, h),
      3 => Affine(0, -1, 1, 0, 0, w),
      _ => Affine.identity,
    };

    final contents = doc.resolve(pageDict['Contents']);
    final parts = <Uint8List>[];
    for (final c in contents is List ? contents : [contents]) {
      final s = doc.resolve(c);
      if (s is PdfStream) parts.add(doc.decodeStream(s).$1);
    }
    final builder = BytesBuilder(copy: false);
    for (final p in parts) {
      builder
        ..add(p)
        ..addByte(0x0a);
    }
    final resources = doc.dict(attr('Resources'));

    final seen = <String>{};
    void warn(String feature) {
      if (seen.add(feature)) {
        onWarning?.call(
          '$path: $feature in PDF images is not supported, '
          'it is left out',
        );
      }
    }

    final image = PdfImage._(
      doc,
      builder.takeBytes(),
      resources,
      rot.multiply(unrotated),
      rotate.isOdd ? h : w,
      rotate.isOdd ? w : h,
    ).._warn = warn;
    // Walk the content once to report unsupported features up front.
    PdfRenderer(doc, null, warn).run(image._content, resources);
    return image;
  }

  static (Map<String, Object?>, Map<String, Object?>)? _firstPage(
    PdfDocument doc,
    Map<String, Object?>? node,
    Map<String, Object?> inherited,
    int depth,
  ) {
    if (node == null || depth > 64) return null;
    final inh = {
      ...inherited,
      for (final k in const ['MediaBox', 'CropBox', 'Rotate', 'Resources'])
        if (node[k] != null) k: node[k],
    };
    final kids = doc.array(node['Kids']);
    if (kids == null) {
      return node['Type'] == 'Pages' ? null : (node, inherited);
    }
    for (final kid in kids) {
      final r = _firstPage(doc, doc.dict(kid), inh, depth + 1);
      if (r != null) return r;
    }
    return null;
  }

  static List<double>? _box(PdfDocument doc, Object? o) {
    final n = doc.numbers(o);
    if (n == null || n.length != 4) return null;
    final (x0, x1) = n[0] < n[2] ? (n[0], n[2]) : (n[2], n[0]);
    final (y0, y1) = n[1] < n[3] ? (n[1], n[3]) : (n[3], n[1]);
    return [x0, y0, x1, y1];
  }

  final PdfDocument _doc;
  final Uint8List _content;
  final Map<String, Object?>? _resources;
  final Affine _pageToPoints;
  void Function(String feature) _warn = _ignore;

  static void _ignore(String _) {}

  @override
  final double width;

  @override
  final double height;

  @override
  BitmapSource rasterize(double scale) =>
      _guard(_doc.path, () => _rasterize(scale));

  BitmapSource _rasterize(double scale) {
    final sw = width * scale;
    final sh = height * scale;
    if (!(sw <= pdfMaxSide && sh <= pdfMaxSide && sw * sh <= pdfMaxPixels)) {
      throw FormatException(
        '${_doc.path}: rendering at ${scale}x needs ${sw.round()} x ${sh.round()} '
        'pixels, more than the $pdfMaxSide px / '
        '${pdfMaxPixels >> 20}M pixel limit',
      );
    }
    var pw = sw.round();
    var ph = sh.round();
    if (pw < 1) pw = 1;
    if (ph < 1) ph = 1;
    final canvas = VectorCanvas(pw, ph)
      ..transform = Affine.scaling(
        pw / width,
        ph / height,
      ).multiply(_pageToPoints);
    PdfRenderer(_doc, canvas, _warn).run(_content, _resources);
    return canvas.toBitmap();
  }
}
