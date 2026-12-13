// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image_codec/shared/bitmap_source.dart';
import 'package:image_codec/shared/vector/vector_image.dart';
import 'package:image_codec/src/shared/vector/svg_dom.dart';
import 'package:image_codec/src/shared/vector/svg_renderer.dart';
import 'package:image_codec/src/shared/vector/svg_values.dart';
import 'package:image_codec/src/shared/vector/vector_canvas.dart';
import 'package:meta/meta.dart';
import 'package:xml/xml.dart';

/// An SVG document rendered through VectorCanvas.
final class SvgImage implements VectorImage {
  SvgImage._(
    this._path,
    this._root,
    this._ids,
    this.width,
    this.height,
    this._viewBox, {
    required this.specFilters,
  });

  /// Parses [bytes] of the file [path]. Throws a [FormatException] whose
  /// message starts with [path] when the document can't be used at all.
  /// Features it skips (text, filters, ...) are reported once each through
  /// [onWarning], naming [path] and the feature.
  // The contract fixes this signature.
  static SvgImage parse(
    Uint8List bytes,
    String path, {
    void Function(String warning)? onWarning,
    bool specFilters = false,
  }) => _guard(
    path,
    () => _parse(bytes, path, onWarning, specFilters: specFilters),
  );

  // ignore: prefer_constructors_over_static_methods
  static SvgImage _parse(
    Uint8List bytes,
    String path,
    void Function(String warning)? onWarning, {
    required bool specFilters,
  }) {
    final XmlDocument document;
    try {
      document = XmlDocument.parse(utf8.decode(bytes, allowMalformed: true));
    } on XmlException catch (error) {
      throw FormatException('$path: invalid SVG: ${error.message}');
    }
    final rootElement = document.rootElement;
    if (rootElement.localName != 'svg') {
      throw FormatException(
        '$path: not an SVG document, the root element is '
        '<${rootElement.localName}>',
      );
    }
    final ids = <String, SvgNode>{};
    final styles = <String>[];
    final root = SvgNode.build(rootElement, ids, styles);
    if (root == null) {
      throw FormatException(
        '$path: elements are nested more than $svgMaxDepth levels deep',
      );
    }
    svgApplyCss(root, styles.join('\n'));

    final warned = <String>{};
    void warn(String feature) {
      if (warned.add(feature)) {
        onWarning?.call('$path: $feature is not supported, it is left out');
      }
    }

    svgScanFilters(root, warn, path, specFilters: specFilters);

    final viewBox = svgParseViewBox(root.attrs['viewBox']);
    double? size(String name) {
      final raw = root.attrs[name]?.trim();
      if (raw == null || raw.isEmpty || raw == 'auto' || raw.endsWith('%')) {
        return null;
      }
      return svgLength(raw, 0);
    }

    var width = size('width');
    var height = size('height');
    if (viewBox != null) {
      if (width == null && height == null) {
        width = viewBox.w;
        height = viewBox.h;
      } else if (width == null) {
        width = height! * viewBox.w / viewBox.h;
      } else {
        height ??= width * viewBox.h / viewBox.w;
      }
    }
    if (width == null || height == null) {
      throw FormatException(
        '$path: the SVG has no usable size, set width and height or a '
        'viewBox on the <svg> element',
      );
    }
    if (!(width > 0) || !(height > 0) || !width.isFinite || !height.isFinite) {
      throw FormatException(
        '$path: the SVG size ${width}x$height is not positive',
      );
    }
    if (width > svgMaxSide || height > svgMaxSide) {
      throw FormatException(
        '$path: the SVG size ${width}x$height is larger than '
        '$svgMaxSide x $svgMaxSide',
      );
    }
    return SvgImage._(
      path,
      root,
      ids,
      width,
      height,
      viewBox,
      specFilters: specFilters,
    );
  }

  final String _path;
  final SvgNode _root;
  final Map<String, SvgNode> _ids;

  /// Applies `filter` as the spec says. By default filters behave like
  /// actool's CoreSVG, which renders no filter effects at all: a filtered
  /// container (`<g>`, `<svg>`, `<a>`, `<switch>`) is drawn unfiltered and
  /// any other filtered element is not drawn, whatever the filter holds
  /// (measured: feGaussianBlur, feDropShadow, feOffset, missing references,
  /// `filter` as attribute or style).
  final bool specFilters;
  final SvgViewBox? _viewBox;

  @override
  final double width;

  @override
  final double height;

  @override
  BitmapSource rasterize(double scale) => _guard(_path, () {
    final w = width * scale;
    final h = height * scale;
    if (!(w <= svgMaxSide && h <= svgMaxSide && w * h <= svgMaxPixels)) {
      throw FormatException(
        '$_path: rendering at ${scale}x needs ${w.round()} x ${h.round()} '
        'pixels, more than the $svgMaxSide px / '
        '${svgMaxPixels >> 20}M pixel limit',
      );
    }
    final pw = math.max(1, w.round());
    final ph = math.max(1, h.round());
    final canvas = VectorCanvas(pw, ph);
    render(canvas, Affine.scaling(pw / width, ph / height));
    return canvas.toBitmap();
  });

  /// Turns anything but a [FormatException] or running out of memory into
  /// a [FormatException] naming [path], so a hostile file fails cleanly.
  static T _guard<T>(String path, T Function() body) {
    try {
      return body();
    } on FormatException {
      rethrow;
      // Hostile input must fail as a FormatException, whatever broke.
      // ignore: avoid_catching_errors
    } on OutOfMemoryError {
      rethrow;
    } on SvgBudgetExceeded {
      throw FormatException(
        '$path: the SVG draws more than $svgMaxWork elements '
        '(nested <use> fan-out)',
      );
      // ignore: avoid_catching_errors
    } on StackOverflowError {
      throw FormatException('$path: the SVG nests references too deeply');
    } on Object catch (error) {
      throw FormatException('$path: corrupt SVG ($error)');
    }
  }

  /// Draws the document onto [canvas], with [base] mapping points to
  /// pixels.
  @visibleForTesting
  void render(VectorCanvas canvas, Affine base) {
    canvas
      ..save()
      ..transform = base;
    final viewBox = _viewBox;
    var viewport = (w: width, h: height);
    if (viewBox != null) {
      canvas.concat(
        svgViewBoxTransform(
          viewBox,
          _root.attrs['preserveAspectRatio'],
          0,
          0,
          width,
          height,
        ),
      );
      viewport = (w: viewBox.w, h: viewBox.h);
    }
    SvgRenderer(
      canvas,
      _ids,
      canvas.transform,
      specFilters: specFilters,
    ).renderRoot(_root, viewport);
    canvas.restore();
  }
}
