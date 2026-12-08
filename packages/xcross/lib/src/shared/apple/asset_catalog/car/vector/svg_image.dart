// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/raster_blend.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/raster_filter.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/svg_color.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/svg_dom.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/svg_filter.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/svg_geometry.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/svg_values.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_image.dart';
import 'package:xml/xml.dart';

/// An SVG document rendered through VectorCanvas.
@internal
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

    _scan(root, warn, path, specFilters: specFilters);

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

const _filterContainers = {'g', 'svg', 'a', 'switch'};

/// Largest SVG side in user units, and per rasterized bitmap (as for PDF).
@internal
const svgMaxSide = 16384;

/// Most pixels in one rasterized bitmap.
@internal
const svgMaxPixels = 64 << 20;

/// Most elements drawn for one rendering, bounding `<use>` fan-out.
@internal
const svgMaxWork = 250000;

/// Thrown by [SvgRenderer] past [svgMaxWork].
@internal
final class SvgBudgetExceeded implements Exception {
  const SvgBudgetExceeded();
}

// --- Unsupported feature scan ---------------------------------------------

void _scan(
  SvgNode node,
  void Function(String) warn,
  String path, {
  required bool specFilters,
}) {
  switch (node.tag) {
    case 'text' || 'tspan' || 'textPath':
      warn('<text>');
      return;
    case 'foreignObject':
      warn('<foreignObject>');
      return;
    case 'animate' ||
        'animateTransform' ||
        'animateMotion' ||
        'animateColor' ||
        'set':
      warn('animation (<${node.tag}>)');
      return;
    case 'image':
      _decodeImage(node, warn, path);
  }
  if (node.tag.startsWith('fe') &&
      node.parent?.tag == 'filter' &&
      !svgSupportedFilterPrimitives.contains(node.tag)) {
    warn('the filter primitive <${node.tag}>');
  }
  final filter = node.props['filter']?.trim();
  if (filter != null &&
      filter != 'none' &&
      !filter.startsWith('url(') &&
      filter != 'inherit') {
    warn('CSS filter functions');
  } else if (filter != null && filter.startsWith('url(') && !specFilters) {
    warn(
      _filterContainers.contains(node.tag)
          ? 'filter on a group (as in Xcode, the group is drawn unfiltered)'
          : 'filter on a shape (as in Xcode, the shape is not drawn)',
    );
  }
  for (final child in node.children) {
    _scan(child, warn, path, specFilters: specFilters);
  }
}

void _decodeImage(SvgNode node, void Function(String) warn, String path) {
  final href = node.attrs['href']?.trim() ?? '';
  if (!href.startsWith('data:')) {
    warn('<image> referencing an external file');
    return;
  }
  final comma = href.indexOf(',');
  if (comma < 0) {
    warn('<image> with a malformed data: URI');
    return;
  }
  final header = href.substring(5, comma).toLowerCase();
  try {
    final payload = href.substring(comma + 1);
    final bytes = header.endsWith(';base64')
        ? base64.decode(payload.replaceAll(RegExp(r'\s'), ''))
        : Uint8List.fromList(utf8.encode(Uri.decodeComponent(payload)));
    if (header.startsWith('image/svg')) {
      node.embedded = SvgImage.parse(
        bytes,
        path,
        onWarning: (w) {
          // Report the nested document's warning through the outer one.
          final feature = w.substring(path.length + 2);
          warn(feature.replaceFirst(' is not supported, it is left out', ''));
        },
      );
      return;
    }
    final decoded = img.decodeImage(bytes);
    if (decoded == null) throw const FormatException('unknown format');
    final rgba = decoded
        .convert(format: img.Format.uint8, numChannels: 4, alpha: 255)
        .getBytes(order: img.ChannelOrder.rgba);
    node.image = (width: decoded.width, height: decoded.height, rgba: rgba);
  } on Object {
    warn('<image> data it cannot decode');
  }
}

// --- Paints and styles ----------------------------------------------------

@internal
sealed class SvgPaint {
  const SvgPaint();

  /// Null for missing or invalid values (the property is then ignored).
  static SvgPaint? parse(String? source) {
    if (source == null) return null;
    final s = source.trim();
    if (s == 'none') return const SvgNoPaint();
    if (s.toLowerCase() == 'currentcolor') return const SvgCurrentColor();
    final url = RegExp(
      r'''^url\(\s*['"]?#([^)'"]+)['"]?\s*\)\s*(.*)$''',
    ).firstMatch(s);
    if (url != null) {
      final rest = url[2]!.trim();
      return SvgUrlPaint(url[1]!.trim(), rest.isEmpty ? null : parse(rest));
    }
    if (s.startsWith('context-')) return const SvgNoPaint();
    final color = svgParseColor(s);
    return color == null ? null : SvgColorPaint(color);
  }
}

@internal
final class SvgNoPaint extends SvgPaint {
  const SvgNoPaint();
}

@internal
final class SvgCurrentColor extends SvgPaint {
  const SvgCurrentColor();
}

@internal
final class SvgColorPaint extends SvgPaint {
  const SvgColorPaint(this.color);

  final VectorColor color;
}

@internal
final class SvgUrlPaint extends SvgPaint {
  const SvgUrlPaint(this.id, this.fallback);

  final String id;
  final SvgPaint? fallback;
}

/// The `url(#id)` in a property value, if any.
String? _urlId(String? value) {
  final p = SvgPaint.parse(value);
  return p is SvgUrlPaint ? p.id : null;
}

/// Initial values of the inherited properties, for the `initial` keyword.
const _initial = {
  'fill': 'black',
  'fill-opacity': '1',
  'fill-rule': 'nonzero',
  'stroke': 'none',
  'stroke-opacity': '1',
  'stroke-width': '1',
  'stroke-linecap': 'butt',
  'stroke-linejoin': 'miter',
  'stroke-miterlimit': '4',
  'stroke-dasharray': 'none',
  'stroke-dashoffset': '0',
  'color': 'black',
  'visibility': 'visible',
  'clip-rule': 'nonzero',
  'paint-order': 'normal',
  'marker-start': 'none',
  'marker-mid': 'none',
  'marker-end': 'none',
};

/// The inherited part of the computed style.
@internal
final class SvgStyle {
  SvgStyle();

  SvgStyle.from(SvgStyle o)
    : fill = o.fill,
      fillOpacity = o.fillOpacity,
      fillRule = o.fillRule,
      stroke = o.stroke,
      strokeOpacity = o.strokeOpacity,
      strokeWidth = o.strokeWidth,
      cap = o.cap,
      join = o.join,
      miterLimit = o.miterLimit,
      dashes = o.dashes,
      dashOffset = o.dashOffset,
      color = o.color,
      visible = o.visible,
      clipRule = o.clipRule,
      paintOrder = o.paintOrder,
      markerStart = o.markerStart,
      markerMid = o.markerMid,
      markerEnd = o.markerEnd;

  SvgPaint fill = const SvgColorPaint(VectorColor.black);
  double fillOpacity = 1;
  FillRule fillRule = FillRule.nonZero;
  SvgPaint stroke = const SvgNoPaint();
  double strokeOpacity = 1;
  double strokeWidth = 1;
  StrokeCap cap = StrokeCap.butt;
  StrokeJoin join = StrokeJoin.miter;
  double miterLimit = 4;
  List<double> dashes = const [];
  double dashOffset = 0;
  VectorColor color = VectorColor.black;
  bool visible = true;
  FillRule clipRule = FillRule.nonZero;

  /// 'fill', 'stroke', 'markers' in painting order.
  List<String> paintOrder = const ['fill', 'stroke', 'markers'];
  String? markerStart;
  String? markerMid;
  String? markerEnd;

  SvgStyle derive(Map<String, String> p, SvgViewport vp) {
    final s = SvgStyle.from(this);
    final diag = math.sqrt((vp.w * vp.w + vp.h * vp.h) / 2);
    String? get(String name) {
      final v = p[name];
      if (v == null || v == 'inherit' || v == 'unset') return null;
      if (v == 'initial') return _initial[name];
      return v;
    }

    final color = get('color');
    if (color != null && color.toLowerCase() != 'currentcolor') {
      s.color = svgParseColor(color) ?? s.color;
    }
    s
      ..fill = SvgPaint.parse(get('fill')) ?? s.fill
      ..stroke = SvgPaint.parse(get('stroke')) ?? s.stroke
      ..fillOpacity = svgOpacity(get('fill-opacity')) ?? s.fillOpacity
      ..strokeOpacity = svgOpacity(get('stroke-opacity')) ?? s.strokeOpacity
      ..fillRule = _rule(get('fill-rule')) ?? s.fillRule
      ..clipRule = _rule(get('clip-rule')) ?? s.clipRule;
    final width = svgLength(get('stroke-width'), diag);
    if (width != null && width >= 0) s.strokeWidth = width;
    s
      ..cap = switch (get('stroke-linecap')) {
        'butt' => StrokeCap.butt,
        'round' => StrokeCap.round,
        'square' => StrokeCap.square,
        _ => s.cap,
      }
      ..join = switch (get('stroke-linejoin')) {
        'miter' || 'miter-clip' || 'arcs' => StrokeJoin.miter,
        'round' => StrokeJoin.round,
        'bevel' => StrokeJoin.bevel,
        _ => s.join,
      };
    final miter = double.tryParse(get('stroke-miterlimit') ?? '');
    if (miter != null && miter >= 1) s.miterLimit = miter;
    final dashes = get('stroke-dasharray');
    if (dashes != null) {
      if (dashes.trim() == 'none') {
        s.dashes = const [];
      } else {
        final values = [
          for (final part in dashes.trim().split(RegExp(r'[\s,]+')))
            svgLength(part, diag),
        ];
        if (values.isNotEmpty && !values.contains(null)) {
          final list = values.cast<double>();
          final valid = list.every((v) => v >= 0) && list.any((v) => v > 0);
          s.dashes = valid ? list : const [];
        }
      }
    }
    final offset = svgLength(get('stroke-dashoffset'), diag);
    if (offset != null) s.dashOffset = offset;
    final visibility = get('visibility');
    if (visibility != null) s.visible = visibility == 'visible';
    final order = get('paint-order');
    if (order != null) {
      final words = order
          .split(RegExp(r'\s+'))
          .where((w) => const {'fill', 'stroke', 'markers'}.contains(w))
          .toList();
      s.paintOrder = [
        ...words,
        for (final w in const ['fill', 'stroke', 'markers'])
          if (!words.contains(w)) w,
      ];
    }
    final marker = get('marker');
    if (marker != null) {
      s
        ..markerStart = marker
        ..markerMid = marker
        ..markerEnd = marker;
    }
    s
      ..markerStart = get('marker-start') ?? s.markerStart
      ..markerMid = get('marker-mid') ?? s.markerMid
      ..markerEnd = get('marker-end') ?? s.markerEnd;
    return s;
  }

  static FillRule? _rule(String? v) => switch (v) {
    'nonzero' => FillRule.nonZero,
    'evenodd' => FillRule.evenOdd,
    _ => null,
  };
}

/// An opacity number or percentage clamped to 0..1.
@internal
double? svgOpacity(String? v) {
  final n = svgNumber(v);
  return n == null ? null : svgUnit(n);
}

// --- Rendering ------------------------------------------------------------

const _shapes = {
  'path',
  'rect',
  'circle',
  'ellipse',
  'line',
  'polyline',
  'polygon',
};

const _graphics = {..._shapes, 'g', 'a', 'svg', 'use', 'switch', 'image'};

const _markable = {'path', 'line', 'polyline', 'polygon'};

const _white = SolidPaint(VectorColor(1, 1, 1));

/// Draws an SVG tree onto a [VectorCanvas].
@internal
final class SvgRenderer {
  SvgRenderer(this.canvas, this.ids, this.host, {this.specFilters = false});

  /// See [SvgImage.specFilters].
  final bool specFilters;

  /// The canvas being drawn; patterns swap in their tile canvas.
  VectorCanvas canvas;
  final Map<String, SvgNode> ids;

  /// The root user space to pixels, for `non-scaling-stroke`.
  final Affine host;
  final List<SvgViewport> _viewports = [];

  /// Elements being instantiated (use, markers, patterns, masks, clips),
  /// to break reference cycles.
  final Set<SvgNode> _active = {};

  /// Elements drawn so far, see [svgMaxWork].
  int _work = 0;

  SvgViewport get _vp => _viewports.last;
  double get _diag => math.sqrt((_vp.w * _vp.w + _vp.h * _vp.h) / 2);

  double _x(String? s) => svgLength(s, _vp.w) ?? 0;
  double _y(String? s) => svgLength(s, _vp.h) ?? 0;

  /// A non-inherited property with `inherit`/`initial`/`unset` resolved.
  String? prop(SvgNode node, String name) {
    final v = node.props[name];
    switch (v) {
      case null || 'initial' || 'unset':
        return null;
      case 'inherit':
        final parent = node.parent;
        return parent == null ? null : prop(parent, name);
    }
    return v;
  }

  /// The style [node] inherits from its own ancestors (for markers,
  /// patterns, masks and clip paths).
  SvgStyle _inherited(SvgNode node) {
    final chain = <SvgNode>[];
    for (SvgNode? n = node; n != null; n = n.parent) {
      chain.add(n);
    }
    var style = SvgStyle();
    for (final n in chain.reversed) {
      style = style.derive(n.props, _vp);
    }
    return style;
  }

  void renderRoot(SvgNode root, SvgViewport viewport) {
    _viewports.add(viewport);
    if (prop(root, 'display') == 'none') return;
    final style = SvgStyle().derive(root.props, viewport);
    _withEffects(root, style, (_) => _children(root, style));
  }

  void _children(SvgNode node, SvgStyle style) {
    for (final child in node.children) {
      _draw(child, style);
    }
  }

  static bool _conditionsPass(SvgNode node) {
    if (node.attrs.containsKey('requiredExtensions')) return false;
    final languages = node.attrs['systemLanguage'];
    if (languages != null) {
      return languages.split(',').any((l) {
        final tag = l.trim().toLowerCase();
        return tag == 'en' || tag.startsWith('en-');
      });
    }
    return true;
  }

  void _draw(SvgNode node, SvgStyle parent) {
    if (++_work > svgMaxWork) throw const SvgBudgetExceeded();
    if (!_graphics.contains(node.tag) || !_conditionsPass(node)) return;
    if (prop(node, 'display') == 'none') return;
    final style = parent.derive(node.props, _vp);
    _withEffects(node, style, (opacity) {
      switch (node.tag) {
        case 'g' || 'a':
          _children(node, style);
        case 'switch':
          for (final child in node.children) {
            if (child.tag.startsWith('fe') ||
                const {
                  'desc',
                  'title',
                  'metadata',
                  'style',
                  'defs',
                }.contains(child.tag)) {
              continue;
            }
            if (_conditionsPass(child)) {
              _draw(child, style);
              break;
            }
          }
        case 'svg':
          _nestedSvg(node, style, null);
        case 'use':
          _use(node, style);
        case 'image':
          if (style.visible) _image(node, opacity);
        default:
          if (style.visible) _shape(node, style, opacity);
      }
    });
  }

  /// Applies transform, clip-path, mask, filter, opacity and blending of
  /// [node] around [content], which gets the opacity left to apply.
  void _withEffects(
    SvgNode node,
    SvgStyle style,
    void Function(double opacity) content,
  ) {
    final opacity = svgOpacity(prop(node, 'opacity')) ?? 1;
    if (opacity <= 0) return;
    final blend =
        svgBlendMode(prop(node, 'mix-blend-mode')) ?? BlendMode.normal;
    canvas
      ..save()
      ..concat(_transform(node));
    try {
      if (!_applyClip(node)) return;
      SvgBox? box;
      var boxDone = false;
      SvgBox? bbox() {
        if (!boxDone) {
          box = _bounds(node, {});
          boxDone = true;
        }
        return box;
      }

      VectorMask? mask;
      final maskValue = prop(node, 'mask');
      if (maskValue != null && maskValue != 'none') {
        final maskNode = ids[_urlId(maskValue)];
        if (maskNode != null && maskNode.tag == 'mask') {
          if (_active.contains(maskNode)) return;
          mask = _renderMask(maskNode, bbox());
          if (mask == null) return;
        }
      }
      LayerFilter? filter;
      final filterValue = prop(node, 'filter');
      if (filterValue != null &&
          filterValue.startsWith('url(') &&
          !specFilters) {
        if (!_filterContainers.contains(node.tag)) return;
      } else if (filterValue != null && filterValue.startsWith('url(')) {
        final filterNode = ids[_urlId(filterValue)];
        if (filterNode == null || filterNode.tag != 'filter') return;
        filter = svgBuildFilter(
          SvgFilterContext(
            chain: _hrefChain(filterNode, 'filter'),
            ctm: canvas.transform,
            bbox: bbox(),
            viewport: _vp,
            prop: prop,
            floodColor: _floodColor,
          ),
        );
        if (filter == null) return;
      }
      final simpleShape =
          _shapes.contains(node.tag) &&
          !(style.fill is! SvgNoPaint && style.stroke is! SvgNoPaint) &&
          !_hasMarkers(node, style);
      final layered =
          mask != null ||
          filter != null ||
          blend != BlendMode.normal ||
          (opacity < 1 && !simpleShape);
      if (layered) {
        canvas.beginLayer(
          opacity: opacity,
          blendMode: blend,
          mask: mask,
          filter: filter,
        );
        content(1);
        canvas.endLayer();
      } else {
        content(opacity);
      }
    } finally {
      canvas.restore();
    }
  }

  VectorColor _floodColor(SvgNode primitive) {
    final raw = prop(primitive, 'flood-color') ?? 'black';
    final color = raw.toLowerCase() == 'currentcolor'
        ? _inherited(primitive).color
        : svgParseColor(raw) ?? VectorColor.black;
    final alpha = svgOpacity(prop(primitive, 'flood-opacity')) ?? 1;
    return color.withAlpha(color.alpha * alpha);
  }

  /// `transform` with `transform-origin` and `transform-box`.
  Affine _transform(SvgNode node) {
    final m = svgParseTransform(prop(node, 'transform'));
    final origin = prop(node, 'transform-origin');
    if (origin == null || identical(m, Affine.identity)) return m;
    final boxKind = prop(node, 'transform-box') ?? 'view-box';
    var x0 = 0.0;
    var y0 = 0.0;
    var w = _vp.w;
    var h = _vp.h;
    if (boxKind != 'view-box') {
      final b = _bounds(node, {});
      if (b != null) {
        x0 = b.x0;
        y0 = b.y0;
        w = b.x1 - b.x0;
        h = b.y1 - b.y0;
      }
    }
    var words = origin.trim().split(RegExp(r'\s+'));
    if (words.length == 1) words = [words[0], 'center'];
    if (const {'top', 'bottom'}.contains(words[0]) ||
        const {'left', 'right'}.contains(words[1])) {
      words = [words[1], words[0]];
    }
    double resolve(String word, double size) => switch (word) {
      'left' || 'top' => 0,
      'center' => size / 2,
      'right' || 'bottom' => size,
      _ => svgLength(word, size) ?? 0,
    };
    final ox = x0 + resolve(words[0], w);
    final oy = y0 + resolve(words[1], h);
    return Affine.translation(
      ox,
      oy,
    ).multiply(m).multiply(Affine.translation(-ox, -oy));
  }

  /// [node] and the elements of tag [tag] it inherits from through href.
  List<SvgNode> _hrefChain(SvgNode node, String tag) {
    final chain = <SvgNode>[node];
    var current = node;
    while (true) {
      final next = _ref(current);
      if (next == null || chain.contains(next) || next.tag != tag) {
        return chain;
      }
      chain.add(next);
      current = next;
    }
  }

  SvgNode? _ref(SvgNode node) {
    final href = node.attrs['href']?.trim();
    if (href == null || !href.startsWith('#')) return null;
    return ids[href.substring(1)];
  }

  /// Nested `<svg>` or a `<symbol>` instantiated by `<use>`.
  void _nestedSvg(SvgNode node, SvgStyle style, SvgNode? use) {
    final x = use == null ? _x(node.attrs['x']) : 0.0;
    final y = use == null ? _y(node.attrs['y']) : 0.0;
    double? size(String name, double ref) {
      final raw = use?.attrs[name] ?? node.attrs[name];
      return raw == null || raw == 'auto' ? null : svgLength(raw, ref);
    }

    final w = size('width', _vp.w) ?? _vp.w;
    final h = size('height', _vp.h) ?? _vp.h;
    if (w <= 0 || h <= 0) return;
    canvas.save();
    final overflow = prop(node, 'overflow');
    if (overflow != 'visible' && overflow != 'auto') {
      canvas.clip((SvgPath()..addRect(x, y, w, h)).toVectorPath());
    }
    final vb = svgParseViewBox(node.attrs['viewBox']);
    if (vb != null) {
      canvas.concat(
        svgViewBoxTransform(vb, node.attrs['preserveAspectRatio'], x, y, w, h),
      );
      _viewports.add((w: vb.w, h: vb.h));
    } else {
      canvas.concat(Affine.translation(x, y));
      _viewports.add((w: w, h: h));
    }
    _children(node, style);
    _viewports.removeLast();
    canvas.restore();
  }

  void _use(SvgNode node, SvgStyle style) {
    final target = _ref(node);
    if (target == null || _active.contains(target)) return;
    _active.add(target);
    canvas
      ..save()
      ..concat(Affine.translation(_x(node.attrs['x']), _y(node.attrs['y'])));
    if (target.tag == 'symbol') {
      _nestedSvg(target, style.derive(target.props, _vp), node);
    } else if (target.tag == 'svg') {
      if (_conditionsPass(target) && prop(target, 'display') != 'none') {
        final s = style.derive(target.props, _vp);
        _withEffects(target, s, (_) => _nestedSvg(target, s, node));
      }
    } else {
      _draw(target, style);
    }
    canvas.restore();
    _active.remove(target);
  }

  void _image(SvgNode node, double opacity) {
    final embedded = node.embedded;
    final image = node.image;
    final double iw;
    final double ih;
    if (embedded is SvgImage) {
      iw = embedded.width;
      ih = embedded.height;
    } else if (image != null) {
      iw = image.width.toDouble();
      ih = image.height.toDouble();
    } else {
      return;
    }
    final x = _x(node.attrs['x']);
    final y = _y(node.attrs['y']);
    double? size(String name, double ref) {
      final raw = node.attrs[name];
      return raw == null || raw == 'auto' ? null : svgLength(raw, ref);
    }

    var w = size('width', _vp.w);
    var h = size('height', _vp.h);
    if (w == null && h != null) w = h * iw / ih;
    if (h == null && w != null) h = w * ih / iw;
    w ??= iw;
    h ??= ih;
    if (w <= 0 || h <= 0) return;
    final par = node.attrs['preserveAspectRatio'];
    final m = svgViewBoxTransform((x: 0, y: 0, w: iw, h: ih), par, x, y, w, h);
    canvas.save();
    final overflow = prop(node, 'overflow');
    if ((par != null && par.contains('slice')) &&
        overflow != 'visible' &&
        overflow != 'auto') {
      canvas.clip((SvgPath()..addRect(x, y, w, h)).toVectorPath());
    }
    if (embedded is SvgImage) {
      if (opacity < 1) canvas.beginLayer(opacity: opacity);
      embedded.render(canvas, canvas.transform.multiply(m));
      if (opacity < 1) canvas.endLayer();
    } else if (image != null) {
      canvas.drawImage(
        image.width,
        image.height,
        image.rgba,
        m,
        opacity: opacity,
      );
    }
    canvas.restore();
  }

  /// The geometry of a basic shape, or null when it renders nothing.
  SvgPath? _shapePath(SvgNode node) {
    final a = node.attrs;
    switch (node.tag) {
      case 'path':
        final d = a['d'];
        return d == null ? null : svgParsePathData(d);
      case 'rect':
        final w = _x(a['width']);
        final h = _y(a['height']);
        if (w <= 0 || h <= 0) return null;
        double? radius(String? raw, double ref) {
          if (raw == null || raw == 'auto') return null;
          final v = svgLength(raw, ref);
          return v == null || v < 0 ? null : v;
        }

        var rx = radius(a['rx'], _vp.w);
        var ry = radius(a['ry'], _vp.h);
        rx ??= ry ?? 0;
        ry ??= rx;
        return SvgPath()..addRoundRect(_x(a['x']), _y(a['y']), w, h, rx, ry);
      case 'circle':
        final r = svgLength(a['r'], _diag) ?? 0;
        if (r <= 0) return null;
        return SvgPath()..addEllipse(_x(a['cx']), _y(a['cy']), r, r);
      case 'ellipse':
        double? radius(String? raw, double ref) =>
            raw == null || raw == 'auto' ? null : svgLength(raw, ref);
        var rx = radius(a['rx'], _vp.w);
        var ry = radius(a['ry'], _vp.h);
        rx ??= ry;
        ry ??= rx;
        if (rx == null || ry == null || rx <= 0 || ry <= 0) return null;
        return SvgPath()..addEllipse(_x(a['cx']), _y(a['cy']), rx, ry);
      case 'line':
        return SvgPath()
          ..moveTo(_x(a['x1']), _y(a['y1']))
          ..lineTo(_x(a['x2']), _y(a['y2']));
      case 'polyline' || 'polygon':
        final v = svgNumbers(a['points'] ?? '');
        if (v.length < 2) return null;
        final path = SvgPath()..moveTo(v[0], v[1]);
        for (var i = 2; i + 1 < v.length; i += 2) {
          path.lineTo(v[i], v[i + 1]);
        }
        if (node.tag == 'polygon') path.close();
        return path;
    }
    return null;
  }

  bool _hasMarkers(SvgNode node, SvgStyle style) {
    if (!_markable.contains(node.tag)) return false;
    bool has(String? v) => v != null && _urlId(v) != null;
    return has(style.markerStart) ||
        has(style.markerMid) ||
        has(style.markerEnd);
  }

  void _shape(SvgNode node, SvgStyle style, double opacity) {
    final path = _shapePath(node);
    if (path == null || path.isEmpty) return;
    final box = path.bounds;
    VectorPath? vector;
    for (final step in style.paintOrder) {
      switch (step) {
        case 'fill':
          final fill = _resolve(style.fill, style, box);
          if (fill != null) {
            canvas.fill(
              vector ??= path.toVectorPath(),
              fill,
              rule: style.fillRule,
              opacity: opacity * style.fillOpacity,
            );
          }
        case 'stroke':
          if (style.strokeWidth <= 0) break;
          final stroke = _resolve(style.stroke, style, box);
          if (stroke == null) break;
          final strokeStyle = StrokeStyle(
            width: style.strokeWidth,
            cap: style.cap,
            join: style.join,
            miterLimit: style.miterLimit,
            dashArray: style.dashes,
            dashOffset: style.dashOffset,
          );
          final inverseHost = host.invert();
          if (prop(node, 'vector-effect') == 'non-scaling-stroke' &&
              inverseHost != null) {
            final rel = inverseHost.multiply(canvas.transform);
            final mapped = SvgPath()..append(path, rel);
            canvas
              ..save()
              ..transform = host
              ..stroke(
                mapped.toVectorPath(),
                strokeStyle,
                _mapPaint(stroke, rel),
                opacity: opacity * style.strokeOpacity,
              )
              ..restore();
          } else {
            canvas.stroke(
              vector ??= path.toVectorPath(),
              strokeStyle,
              stroke,
              opacity: opacity * style.strokeOpacity,
            );
          }
        default:
          if (_markable.contains(node.tag)) _markers(path, style);
      }
    }
  }

  static VectorPaint _mapPaint(VectorPaint paint, Affine m) => switch (paint) {
    SolidPaint() => paint,
    LinearGradientPaint() => LinearGradientPaint(
      x1: paint.x1,
      y1: paint.y1,
      x2: paint.x2,
      y2: paint.y2,
      stops: paint.stops,
      spread: paint.spread,
      transform: m.multiply(paint.transform),
      interpolation: paint.interpolation,
    ),
    RadialGradientPaint() => RadialGradientPaint(
      cx: paint.cx,
      cy: paint.cy,
      r: paint.r,
      fx: paint.fx,
      fy: paint.fy,
      fr: paint.fr,
      stops: paint.stops,
      spread: paint.spread,
      transform: m.multiply(paint.transform),
      interpolation: paint.interpolation,
    ),
    PatternPaint() => PatternPaint(
      width: paint.width,
      height: paint.height,
      draw: paint.draw,
      transform: m.multiply(paint.transform),
    ),
  };

  void _markers(SvgPath path, SvgStyle style) {
    final start = ids[_urlId(style.markerStart)];
    final mid = ids[_urlId(style.markerMid)];
    final end = ids[_urlId(style.markerEnd)];
    if (start == null && mid == null && end == null) return;
    final vertices = path.markerVertices();
    for (var i = 0; i < vertices.length; i++) {
      final v = vertices[i];
      final first = i == 0;
      final last = i == vertices.length - 1;
      final marker = first ? start : (last ? end : mid);
      if (marker != null && marker.tag == 'marker') {
        _marker(marker, v.x, v.y, v.angle, style.strokeWidth, first);
      }
      if (first && last && end != null && end.tag == 'marker') {
        _marker(end, v.x, v.y, v.angle, style.strokeWidth, false);
      }
    }
  }

  void _marker(
    SvgNode marker,
    double x,
    double y,
    double angle,
    double strokeWidth,
    bool isStart,
  ) {
    if (_active.contains(marker)) return;
    final a = marker.attrs;
    final mw = svgLength(a['markerWidth'], _vp.w) ?? 3;
    final mh = svgLength(a['markerHeight'], _vp.h) ?? 3;
    if (mw <= 0 || mh <= 0) return;
    final scale = a['markerUnits'] == 'userSpaceOnUse' ? 1.0 : strokeWidth;
    final orient = a['orient']?.trim() ?? '0';
    final double theta;
    if (orient == 'auto') {
      theta = angle;
    } else if (orient == 'auto-start-reverse') {
      theta = isStart ? angle + math.pi : angle;
    } else {
      theta = _angle(orient);
    }
    final vb = svgParseViewBox(a['viewBox']);
    final m = vb == null
        ? Affine.identity
        : svgViewBoxTransform(vb, a['preserveAspectRatio'], 0, 0, mw, mh);
    double ref(String? raw, double size, bool horizontal) =>
        switch (raw?.trim()) {
          'left' || 'top' => horizontal ? (vb?.x ?? 0) : (vb?.y ?? 0),
          'center' =>
            horizontal
                ? (vb == null ? size / 2 : vb.x + vb.w / 2)
                : (vb == null ? size / 2 : vb.y + vb.h / 2),
          'right' || 'bottom' =>
            horizontal
                ? (vb == null ? size : vb.x + vb.w)
                : (vb == null ? size : vb.y + vb.h),
          _ => svgLength(raw, horizontal ? (vb?.w ?? mw) : (vb?.h ?? mh)) ?? 0,
        };
    final (px, py) = m.apply(
      ref(a['refX'], mw, true),
      ref(a['refY'], mh, false),
    );
    canvas
      ..save()
      ..concat(
        Affine.translation(
          x,
          y,
        ).multiply(Affine.rotation(theta)).multiply(Affine.scaling(scale)),
      );
    final overflow = prop(marker, 'overflow');
    if (overflow != 'visible' && overflow != 'auto') {
      canvas.clip((SvgPath()..addRect(-px, -py, mw, mh)).toVectorPath());
    }
    canvas.concat(Affine.translation(-px, -py).multiply(m));
    _active.add(marker);
    _viewports.add(vb == null ? (w: mw, h: mh) : (w: vb.w, h: vb.h));
    _children(marker, _inherited(marker));
    _viewports.removeLast();
    _active.remove(marker);
    canvas.restore();
  }

  static double _angle(String source) {
    final m = RegExp(
      r'^([+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)\s*(deg|rad|grad|turn)?$',
    ).firstMatch(source.trim());
    if (m == null) return 0;
    final v = double.parse(m[1]!);
    return switch (m[2]) {
      'rad' => v,
      'grad' => v * math.pi / 200,
      'turn' => v * 2 * math.pi,
      _ => v * math.pi / 180,
    };
  }

  VectorPaint? _resolve(SvgPaint paint, SvgStyle style, SvgBox? box) {
    switch (paint) {
      case SvgNoPaint():
        return null;
      case SvgCurrentColor():
        return SolidPaint(style.color);
      case SvgColorPaint(:final color):
        return SolidPaint(color);
      case SvgUrlPaint(:final id, :final fallback):
        final target = ids[id];
        switch (target?.tag) {
          case 'linearGradient' || 'radialGradient':
            return _gradient(target!, box);
          case 'pattern':
            return _pattern(target!, box);
        }
        return fallback == null ? null : _resolve(fallback, style, box);
    }
  }

  /// The gradient chain: [node], then what its href points to, and so on.
  List<SvgNode> _gradientChain(SvgNode node) {
    final chain = <SvgNode>[node];
    var current = node;
    while (true) {
      final next = _ref(current);
      if (next == null ||
          chain.contains(next) ||
          (next.tag != 'linearGradient' && next.tag != 'radialGradient')) {
        return chain;
      }
      chain.add(next);
      current = next;
    }
  }

  VectorPaint? _gradient(SvgNode node, SvgBox? box) {
    final chain = _gradientChain(node);
    String? attr(String name) {
      for (final n in chain) {
        // Geometry attributes only come from gradients of the same kind.
        if (n.tag != node.tag &&
            const {
              'x1',
              'y1',
              'x2',
              'y2',
              'cx',
              'cy',
              'r',
              'fx',
              'fy',
              'fr',
            }.contains(name)) {
          continue;
        }
        final v = n.attrs[name];
        if (v != null) return v;
      }
      return null;
    }

    // Stops blend like actool's CoreSVG (GradientInterpolation.coreSvg), not
    // in sRGB as SVG 1.1 and rsvg do: straight (not premultiplied) in Generic
    // RGB, gamma 1.8. So a #000-#fff ramp is 146 at t=0.5 (spec 128) and #f00
    // (outside Generic RGB) comes out (255, 38, 1). CoreSVG also ignores
    // color-interpolation and dithers (not reproduced). Solid fills and PDF
    // shadings are plain sRGB.
    final stops = <GradientStop>[];
    final stopSource = chain.firstWhere(
      (n) => n.children.any((c) => c.tag == 'stop'),
      orElse: () => node,
    );
    var last = 0.0;
    for (final stop in stopSource.children.where((c) => c.tag == 'stop')) {
      final offset = math.max(
        last,
        svgUnit(svgNumber(stop.attrs['offset']) ?? 0),
      );
      last = offset;
      final rawColor = prop(stop, 'stop-color')?.trim() ?? 'black';
      final VectorColor color;
      if (rawColor.toLowerCase() == 'currentcolor') {
        color = _inherited(stop).color;
      } else {
        color = svgParseColor(rawColor) ?? VectorColor.black;
      }
      final alpha = color.alpha * (svgOpacity(prop(stop, 'stop-opacity')) ?? 1);
      stops.add(GradientStop(offset, color.withAlpha(alpha)));
    }
    if (stops.isEmpty) return null;
    if (stops.length == 1) return SolidPaint(stops.single.color);

    final userSpace = attr('gradientUnits') == 'userSpaceOnUse';
    var transform = svgParseTransform(attr('gradientTransform'));
    double coord(String name, String fallback, double reference) {
      final raw = attr(name) ?? fallback;
      if (userSpace) return svgLength(raw, reference) ?? 0;
      return svgNumber(raw) ?? svgLength(raw, 1) ?? 0;
    }

    if (!userSpace) {
      if (box == null) return null;
      final w = box.x1 - box.x0;
      final h = box.y1 - box.y0;
      if (w <= 0 || h <= 0) return null;
      transform = Affine(w, 0, 0, h, box.x0, box.y0).multiply(transform);
    }
    final spread = switch (attr('spreadMethod')) {
      'reflect' => GradientSpread.reflect,
      'repeat' => GradientSpread.repeat,
      _ => GradientSpread.pad,
    };
    if (node.tag == 'linearGradient') {
      return LinearGradientPaint(
        x1: coord('x1', '0%', _vp.w),
        y1: coord('y1', '0%', _vp.h),
        x2: coord('x2', '100%', _vp.w),
        y2: coord('y2', '0%', _vp.h),
        stops: stops,
        spread: spread,
        transform: transform,
        interpolation: GradientInterpolation.coreSvg,
      );
    }
    final cx = coord('cx', '50%', _vp.w);
    final cy = coord('cy', '50%', _vp.h);
    final r = coord('r', '50%', _diag);
    if (r <= 0) return SolidPaint(stops.last.color);
    return RadialGradientPaint(
      cx: cx,
      cy: cy,
      r: r,
      fx: attr('fx') == null ? cx : coord('fx', '50%', _vp.w),
      fy: attr('fy') == null ? cy : coord('fy', '50%', _vp.h),
      fr: coord('fr', '0%', _diag),
      stops: stops,
      spread: spread,
      transform: transform,
      interpolation: GradientInterpolation.coreSvg,
    );
  }

  VectorPaint? _pattern(SvgNode node, SvgBox? box) {
    final chain = _hrefChain(node, 'pattern');
    String? attr(String name) {
      for (final n in chain) {
        final v = n.attrs[name];
        if (v != null) return v;
      }
      return null;
    }

    final content = chain.firstWhere(
      (n) => n.children.isNotEmpty,
      orElse: () => node,
    );
    if (content.children.isEmpty) return null;
    final obb = attr('patternUnits') != 'userSpaceOnUse';
    final contentObb = attr('patternContentUnits') == 'objectBoundingBox';
    final needsBox = obb || contentObb;
    if (needsBox && box == null) return null;
    final bx = box?.x0 ?? 0;
    final by = box?.y0 ?? 0;
    final bw = box == null ? 0.0 : box.x1 - box.x0;
    final bh = box == null ? 0.0 : box.y1 - box.y0;
    if (needsBox && (bw <= 0 || bh <= 0)) return null;
    double value(String name, String fallback, double ref, double boxSize) {
      final raw = attr(name) ?? fallback;
      if (obb) return (svgNumber(raw) ?? svgLength(raw, 1) ?? 0) * boxSize;
      return svgLength(raw, ref) ?? 0;
    }

    final x = value('x', '0', _vp.w, bw) + (obb ? bx : 0);
    final y = value('y', '0', _vp.h, bh) + (obb ? by : 0);
    final w = value('width', '0', _vp.w, bw);
    final h = value('height', '0', _vp.h, bh);
    if (w <= 0 || h <= 0) return null;
    final vb = svgParseViewBox(attr('viewBox'));
    final Affine contentTransform;
    if (vb != null) {
      contentTransform = svgViewBoxTransform(
        vb,
        attr('preserveAspectRatio'),
        0,
        0,
        w,
        h,
      );
    } else if (contentObb) {
      contentTransform = Affine(bw, 0, 0, bh, 0, 0);
    } else {
      contentTransform = Affine.identity;
    }
    final viewport = vb == null ? _vp : (w: vb.w, h: vb.h);
    return PatternPaint(
      width: w,
      height: h,
      transform: svgParseTransform(
        attr('patternTransform'),
      ).multiply(Affine.translation(x, y)),
      draw: (tile) {
        if (_active.contains(content)) return;
        final saved = canvas;
        canvas = tile;
        _active.add(content);
        _viewports.add(viewport);
        tile
          ..save()
          ..concat(contentTransform);
        _children(content, _inherited(content));
        tile.restore();
        _viewports.removeLast();
        _active.remove(content);
        canvas = saved;
      },
    );
  }

  VectorMask? _renderMask(SvgNode mask, SvgBox? box) {
    final a = mask.attrs;
    final obb = a['maskUnits'] != 'userSpaceOnUse';
    final contentObb = a['maskContentUnits'] == 'objectBoundingBox';
    if ((obb || contentObb) && box == null) return null;
    final bx = box?.x0 ?? 0;
    final by = box?.y0 ?? 0;
    final bw = box == null ? 0.0 : box.x1 - box.x0;
    final bh = box == null ? 0.0 : box.y1 - box.y0;
    double value(String name, String fallback, double ref, double boxSize) {
      final raw = a[name] ?? fallback;
      if (obb) return (svgNumber(raw) ?? svgLength(raw, 1) ?? 0) * boxSize;
      return svgLength(raw, ref) ?? 0;
    }

    final x = value('x', '-10%', _vp.w, bw) + (obb ? bx : 0);
    final y = value('y', '-10%', _vp.h, bh) + (obb ? by : 0);
    final w = value('width', '120%', _vp.w, bw);
    final h = value('height', '120%', _vp.h, bh);
    if (w <= 0 || h <= 0) return null;
    final type = prop(mask, 'mask-type') == 'alpha'
        ? MaskType.alpha
        : MaskType.luminance;
    return canvas.renderMask(() {
      _active.add(mask);
      canvas
        ..save()
        ..clip((SvgPath()..addRect(x, y, w, h)).toVectorPath());
      if (contentObb) canvas.concat(Affine(bw, 0, 0, bh, bx, by));
      _children(mask, _inherited(mask));
      canvas.restore();
      _active.remove(mask);
    }, type: type);
  }

  /// Bounds of [node]'s geometry in its own user space (without its
  /// transform), for objectBoundingBox units.
  SvgBox? _bounds(SvgNode node, Set<SvgNode> visiting) {
    if (_shapes.contains(node.tag)) return _shapePath(node)?.bounds;
    if (node.tag == 'image') {
      final w = svgLength(node.attrs['width'], _vp.w);
      final h = svgLength(node.attrs['height'], _vp.h);
      if (w == null || h == null) return null;
      final x = _x(node.attrs['x']);
      final y = _y(node.attrs['y']);
      return (x0: x, y0: y, x1: x + w, y1: y + h);
    }
    if (!visiting.add(node)) return null;
    SvgBox? box;
    if (node.tag == 'use') {
      final target = _ref(node);
      if (target != null) {
        final inner = _bounds(target, visiting);
        if (inner != null) {
          final m = Affine.translation(
            _x(node.attrs['x']),
            _y(node.attrs['y']),
          ).multiply(svgParseTransform(prop(target, 'transform')));
          box = svgMapBox(inner, m);
        }
      }
    } else {
      for (final child in node.children) {
        if (!_graphics.contains(child.tag)) continue;
        if (prop(child, 'display') == 'none') continue;
        final inner = _bounds(child, visiting);
        if (inner == null) continue;
        box = svgUnionBox(
          box,
          svgMapBox(inner, svgParseTransform(prop(child, 'transform'))),
        );
      }
    }
    visiting.remove(node);
    return box;
  }

  /// Applies [node]'s `clip-path`. False when it clips everything away.
  bool _applyClip(SvgNode node) {
    final clip = ids[_urlId(prop(node, 'clip-path'))];
    if (clip == null || clip.tag != 'clipPath') return true;
    if (_active.contains(clip)) return false;
    _active.add(clip);
    try {
      return _clipWith(clip, node);
    } finally {
      _active.remove(clip);
    }
  }

  bool _clipWith(SvgNode clip, SvgNode target) {
    var m = _transform(clip);
    if (clip.attrs['clipPathUnits'] == 'objectBoundingBox') {
      final box = _bounds(target, {});
      if (box == null) {
        canvas.clip(VectorPath());
        return false;
      }
      m = m.multiply(
        Affine(box.x1 - box.x0, 0, 0, box.y1 - box.y0, box.x0, box.y0),
      );
    }
    final shapes = <({SvgPath path, FillRule rule, SvgNode node})>[];
    void add(SvgNode child, SvgStyle parent, Affine base) {
      if (!_conditionsPass(child)) return;
      if (prop(child, 'display') == 'none') return;
      final s = parent.derive(child.props, _vp);
      final t = base.multiply(_transform(child));
      if (child.tag == 'use') {
        final target = _ref(child);
        if (target == null || !_shapes.contains(target.tag)) return;
        add(
          target,
          s,
          t.multiply(
            Affine.translation(_x(child.attrs['x']), _y(child.attrs['y'])),
          ),
        );
        return;
      }
      if (!_shapes.contains(child.tag) || !s.visible) return;
      final shape = _shapePath(child);
      if (shape == null || shape.isEmpty) return;
      shapes.add((
        path: SvgPath()..append(shape, t),
        rule: s.clipRule,
        node: child,
      ));
    }

    final clipStyle = _inherited(clip);
    for (final child in clip.children) {
      add(child, clipStyle, m);
    }
    final ownClip = ids[_urlId(prop(clip, 'clip-path'))];
    if (ownClip != null && ownClip.tag == 'clipPath') {
      if (_active.contains(ownClip)) return false;
      _active.add(ownClip);
      final ok = _clipWith(ownClip, target);
      _active.remove(ownClip);
      if (!ok) return false;
    }
    if (shapes.isEmpty) {
      canvas.clip(VectorPath());
      return false;
    }
    bool hasOwnClip(SvgNode n) {
      final c = ids[_urlId(prop(n, 'clip-path'))];
      return c != null && c.tag == 'clipPath';
    }

    if (shapes.length == 1 && !hasOwnClip(shapes.single.node)) {
      canvas.clip(shapes.single.path.toVectorPath(), rule: shapes.single.rule);
      return true;
    }
    // The union of shapes with their own rules: an alpha mask.
    final mask = canvas.renderMask(() {
      for (final shape in shapes) {
        canvas.save();
        final childClip = ids[_urlId(prop(shape.node, 'clip-path'))];
        if (childClip != null &&
            childClip.tag == 'clipPath' &&
            !_active.contains(childClip)) {
          _active.add(childClip);
          _clipWith(childClip, shape.node);
          _active.remove(childClip);
        }
        canvas
          ..fill(shape.path.toVectorPath(), _white, rule: shape.rule)
          ..restore();
      }
    }, type: MaskType.alpha);
    canvas.clipToMask(mask);
    return true;
  }
}
