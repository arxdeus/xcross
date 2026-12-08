// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/bitmap_source.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/svg_color.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/svg_geometry.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_canvas.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/vector/vector_image.dart';
import 'package:xml/xml.dart';

/// An SVG document rendered through VectorCanvas.
@internal
final class SvgImage implements VectorImage {
  SvgImage._(this._root, this._ids, this.width, this.height, this._viewBox);

  /// Parses [bytes] of the file [path]. Throws a [FormatException] whose
  /// message starts with [path] when the document can't be used at all.
  /// Features it skips (text, filters, ...) are reported once each through
  /// [onWarning], naming [path] and the feature.
  // The contract fixes this signature.
  // ignore: prefer_constructors_over_static_methods
  static SvgImage parse(
    Uint8List bytes,
    String path, {
    void Function(String warning)? onWarning,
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
    _applyCss(root, _parseCss(styles.join('\n')));

    final warned = <String>{};
    void warn(String feature) {
      if (warned.add(feature)) {
        onWarning?.call('$path: $feature is not supported, it is left out');
      }
    }

    _scan(root, ids, warn);

    final viewBox = _parseViewBox(root.attrs['viewBox']);
    double? size(String name) {
      final raw = root.attrs[name]?.trim();
      if (raw == null || raw.isEmpty || raw == 'auto' || raw.endsWith('%')) {
        return null;
      }
      return _length(raw, 0);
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
    return SvgImage._(root, ids, width, height, viewBox);
  }

  final SvgNode _root;
  final Map<String, SvgNode> _ids;
  final SvgViewBox? _viewBox;

  @override
  final double width;

  @override
  final double height;

  @override
  BitmapSource rasterize(double scale) {
    final pw = math.max(1, (width * scale).round());
    final ph = math.max(1, (height * scale).round());
    final canvas = VectorCanvas(pw, ph);
    render(canvas, Affine.scaling(pw / width, ph / height));
    return canvas.toBitmap();
  }

  /// Draws the document onto [canvas], with [base] mapping points to
  /// pixels.
  @visibleForTesting
  void render(VectorCanvas canvas, Affine base) {
    canvas.transform = base;
    final viewBox = _viewBox;
    var viewport = (w: width, h: height);
    if (viewBox != null) {
      canvas.concat(
        _viewBoxTransform(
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
    SvgRenderer(canvas, _ids).renderRoot(_root, viewport);
  }
}

// --- Document model -------------------------------------------------------

@internal
final class SvgNode {
  SvgNode(this.tag, this.attrs, this.props);

  /// Builds the tree under [element], collecting ids and <style> text.
  factory SvgNode.build(
    XmlElement element,
    Map<String, SvgNode> ids,
    List<String> styles,
  ) {
    final attrs = <String, String>{};
    for (final attribute in element.attributes) {
      final name = attribute.name;
      final key = name.local == 'href' ? 'href' : name.local;
      if (name.prefix == 'xlink' || name.local != 'href') {
        attrs.putIfAbsent(key, () => attribute.value);
      } else {
        attrs[key] = attribute.value;
      }
    }
    final props = <String, String>{
      for (final entry in attrs.entries)
        if (_presentation.contains(entry.key)) entry.key: entry.value.trim(),
    };
    final node = SvgNode(element.localName, attrs, props);
    final id = attrs['id'];
    if (id != null) ids.putIfAbsent(id, () => node);
    if (node.tag == 'style') {
      final type = attrs['type'];
      if (type == null || type.isEmpty || type == 'text/css') {
        styles.add(
          element.children
              .map((c) => c is XmlText || c is XmlCDATA ? c.value ?? '' : '')
              .join(),
        );
      }
    }
    for (final child in element.childElements) {
      node.children.add(SvgNode.build(child, ids, styles));
    }
    return node;
  }

  final String tag;
  final Map<String, String> attrs;

  /// Specified style properties: presentation attributes, then CSS rules,
  /// then the `style` attribute.
  final Map<String, String> props;
  final List<SvgNode> children = [];

  /// Decoded `<image>` pixels.
  ({int width, int height, Uint8List rgba})? image;
}

const _presentation = {
  'fill',
  'fill-opacity',
  'fill-rule',
  'stroke',
  'stroke-width',
  'stroke-opacity',
  'stroke-linecap',
  'stroke-linejoin',
  'stroke-miterlimit',
  'stroke-dasharray',
  'stroke-dashoffset',
  'opacity',
  'color',
  'display',
  'visibility',
  'clip-path',
  'clip-rule',
  'stop-color',
  'stop-opacity',
  'mask',
  'filter',
  'marker',
  'marker-start',
  'marker-mid',
  'marker-end',
};

// --- CSS ------------------------------------------------------------------

@internal
final class SvgCssRule {
  SvgCssRule(this.tag, this.id, this.classes, this.order, this.decls);

  final String? tag;
  final String? id;
  final List<String> classes;
  final int order;
  final Map<String, String> decls;

  int get specificity =>
      (id == null ? 0 : 10000) + classes.length * 100 + (tag == null ? 0 : 1);

  bool matches(SvgNode node) {
    if (tag != null && tag != node.tag) return false;
    if (id != null && node.attrs['id'] != id) return false;
    if (classes.isEmpty) return true;
    final own = (node.attrs['class'] ?? '').split(RegExp(r'\s+'));
    return classes.every(own.contains);
  }
}

final _simpleSelector = RegExp(r'^(\*|[A-Za-z][\w-]*)?((?:[#.][\w-]+)*)$');

Map<String, String> _parseDeclarations(String source) {
  final result = <String, String>{};
  for (final decl in source.split(';')) {
    final colon = decl.indexOf(':');
    if (colon < 0) continue;
    final key = decl.substring(0, colon).trim().toLowerCase();
    var value = decl.substring(colon + 1).trim();
    value = value.replaceFirst(RegExp(r'\s*!important$'), '');
    if (key.isNotEmpty && value.isNotEmpty) result[key] = value;
  }
  return result;
}

List<SvgCssRule> _parseCss(String source) {
  final rules = <SvgCssRule>[];
  final text = source.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
  var order = 0;
  for (final block in RegExp(r'([^{}]*)\{([^{}]*)\}').allMatches(text)) {
    final selectorText = block[1]!.trim();
    if (selectorText.startsWith('@')) continue;
    final decls = _parseDeclarations(block[2]!);
    for (final selector in selectorText.split(',')) {
      final m = _simpleSelector.firstMatch(selector.trim());
      if (m == null || selector.trim().isEmpty) continue;
      final tag = m[1] == null || m[1] == '*' ? null : m[1];
      String? id;
      final classes = <String>[];
      for (final part in RegExp(r'([#.])([\w-]+)').allMatches(m[2]!)) {
        if (part[1] == '#') {
          id = part[2];
        } else {
          classes.add(part[2]!);
        }
      }
      rules.add(SvgCssRule(tag, id, classes, order++, decls));
    }
  }
  return rules..sort((a, b) {
    final bySpecificity = a.specificity.compareTo(b.specificity);
    return bySpecificity != 0 ? bySpecificity : a.order.compareTo(b.order);
  });
}

void _applyCss(SvgNode node, List<SvgCssRule> rules) {
  for (final rule in rules) {
    if (rule.matches(node)) node.props.addAll(rule.decls);
  }
  final style = node.attrs['style'];
  if (style != null) node.props.addAll(_parseDeclarations(style));
  for (final child in node.children) {
    _applyCss(child, rules);
  }
}

// --- Unsupported feature scan ---------------------------------------------

void _scan(SvgNode node, Map<String, SvgNode> ids, void Function(String) warn) {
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
      _decodeImage(node, warn);
  }
  bool active(String name) {
    final v = node.props[name];
    return v != null && v != 'none' && v != 'inherit';
  }

  if (active('filter')) warn('filter');
  if (active('mask')) warn('mask');
  if (active('marker') ||
      active('marker-start') ||
      active('marker-mid') ||
      active('marker-end')) {
    warn('marker');
  }
  for (final name in const ['fill', 'stroke']) {
    final paint = SvgPaint.parse(node.props[name]);
    if (paint is SvgUrlPaint && ids[paint.id]?.tag == 'pattern') {
      warn('pattern');
    }
  }
  for (final child in node.children) {
    _scan(child, ids, warn);
  }
}

void _decodeImage(SvgNode node, void Function(String) warn) {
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
  if (header.startsWith('image/svg')) {
    warn('<image> embedding an SVG');
    return;
  }
  try {
    final payload = href.substring(comma + 1);
    final bytes = header.endsWith(';base64')
        ? base64.decode(payload.replaceAll(RegExp(r'\s'), ''))
        : Uint8List.fromList(utf8.encode(Uri.decodeComponent(payload)));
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

// --- Values ---------------------------------------------------------------

final _lengthPattern = RegExp(
  r'^\s*([+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)\s*([a-zA-Z%]*)\s*$',
);

/// A length in user units; percentages are of [reference]. Null if invalid.
double? _length(String? source, double reference) {
  if (source == null) return null;
  final m = _lengthPattern.firstMatch(source);
  if (m == null) return null;
  final v = double.parse(m[1]!);
  return switch (m[2]!.toLowerCase()) {
    '' || 'px' => v,
    '%' => v * reference / 100,
    'pt' => v * 4 / 3,
    'pc' => v * 16,
    'in' => v * 96,
    'cm' => v * 96 / 2.54,
    'mm' => v * 96 / 25.4,
    'q' => v * 96 / 101.6,
    'em' || 'rem' => v * 16,
    'ex' => v * 8,
    _ => null,
  };
}

double? _number(String? source) {
  if (source == null) return null;
  final s = source.trim();
  if (s.endsWith('%')) {
    final v = double.tryParse(s.substring(0, s.length - 1));
    return v == null ? null : v / 100;
  }
  return double.tryParse(s);
}

double _unit(double v) => v.isNaN ? 0 : (v < 0 ? 0 : (v > 1 ? 1 : v));

@internal
typedef SvgViewBox = ({double x, double y, double w, double h});
@internal
typedef SvgViewport = ({double w, double h});

SvgViewBox? _parseViewBox(String? source) {
  if (source == null) return null;
  final v = svgNumbers(source);
  if (v.length != 4 || !(v[2] > 0) || !(v[3] > 0)) return null;
  return (x: v[0], y: v[1], w: v[2], h: v[3]);
}

/// The viewBox to viewport mapping with `preserveAspectRatio`.
Affine _viewBoxTransform(
  SvgViewBox vb,
  String? par,
  double x,
  double y,
  double w,
  double h,
) {
  final words = (par ?? '')
      .trim()
      .split(RegExp(r'\s+'))
      .where((s) => s.isNotEmpty && s != 'defer')
      .toList();
  final align = words.isEmpty ? 'xMidYMid' : words[0];
  final slice = words.length > 1 && words[1] == 'slice';
  var sx = w / vb.w;
  var sy = h / vb.h;
  if (align == 'none') {
    return Affine(sx, 0, 0, sy, x - vb.x * sx, y - vb.y * sy);
  }
  final s = slice ? math.max(sx, sy) : math.min(sx, sy);
  sx = s;
  sy = s;
  var tx = x - vb.x * s;
  var ty = y - vb.y * s;
  final extraX = w - vb.w * s;
  final extraY = h - vb.h * s;
  if (align.contains('xMid')) tx += extraX / 2;
  if (align.contains('xMax')) tx += extraX;
  if (align.contains('YMid')) ty += extraY / 2;
  if (align.contains('YMax')) ty += extraY;
  return Affine(sx, 0, 0, sy, tx, ty);
}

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
      return SvgUrlPaint(url[1]!, rest.isEmpty ? null : parse(rest));
    }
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
      clipRule = o.clipRule;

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

  SvgStyle derive(Map<String, String> p, SvgViewport vp) {
    final s = SvgStyle.from(this);
    final diag = math.sqrt((vp.w * vp.w + vp.h * vp.h) / 2);
    String? get(String name) {
      final v = p[name];
      return v == null || v == 'inherit' ? null : v;
    }

    final color = get('color');
    if (color != null) {
      if (color.toLowerCase() != 'currentcolor') {
        s.color = svgParseColor(color) ?? s.color;
      }
    }
    s
      ..fill = SvgPaint.parse(get('fill')) ?? s.fill
      ..stroke = SvgPaint.parse(get('stroke')) ?? s.stroke
      ..fillOpacity = _opacity(get('fill-opacity')) ?? s.fillOpacity
      ..strokeOpacity = _opacity(get('stroke-opacity')) ?? s.strokeOpacity
      ..fillRule = _rule(get('fill-rule')) ?? s.fillRule
      ..clipRule = _rule(get('clip-rule')) ?? s.clipRule;
    final width = _length(get('stroke-width'), diag);
    if (width != null && width >= 0) s.strokeWidth = width;
    s.cap = switch (get('stroke-linecap')) {
      'butt' => StrokeCap.butt,
      'round' => StrokeCap.round,
      'square' => StrokeCap.square,
      _ => s.cap,
    };
    s.join = switch (get('stroke-linejoin')) {
      'miter' || 'miter-clip' => StrokeJoin.miter,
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
            _length(part, diag),
        ];
        if (values.isNotEmpty && !values.contains(null)) {
          final list = values.cast<double>();
          final valid = list.every((v) => v >= 0) && list.any((v) => v > 0);
          s.dashes = valid ? list : const [];
        }
      }
    }
    final offset = _length(get('stroke-dashoffset'), diag);
    if (offset != null) s.dashOffset = offset;
    final visibility = get('visibility');
    if (visibility != null) s.visible = visibility == 'visible';
    return s;
  }

  static double? _opacity(String? v) {
    final n = _number(v);
    return n == null ? null : _unit(n);
  }

  static FillRule? _rule(String? v) => switch (v) {
    'nonzero' => FillRule.nonZero,
    'evenodd' => FillRule.evenOdd,
    _ => null,
  };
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

@internal
final class SvgRenderer {
  SvgRenderer(this.canvas, this.ids);

  final VectorCanvas canvas;
  final Map<String, SvgNode> ids;
  final List<SvgViewport> _viewports = [];
  final Set<SvgNode> _active = {};

  SvgViewport get _vp => _viewports.last;
  double get _diag => math.sqrt((_vp.w * _vp.w + _vp.h * _vp.h) / 2);

  double _x(String? s, [double fallback = 0]) => _length(s, _vp.w) ?? fallback;
  double _y(String? s, [double fallback = 0]) => _length(s, _vp.h) ?? fallback;

  void renderRoot(SvgNode root, SvgViewport viewport) {
    _viewports.add(viewport);
    final style = SvgStyle().derive(root.props, viewport);
    if (root.props['display'] == 'none') return;
    final opacity = SvgStyle._opacity(root.props['opacity']) ?? 1;
    if (opacity <= 0) return;
    canvas.save();
    _applyClip(root, style);
    if (opacity < 1) canvas.beginLayer(opacity: opacity);
    _children(root, style);
    if (opacity < 1) canvas.endLayer();
    canvas.restore();
  }

  void _children(SvgNode node, SvgStyle style) {
    for (final child in node.children) {
      _draw(child, style);
    }
  }

  void _draw(SvgNode node, SvgStyle parent) {
    final tag = node.tag;
    final renderable =
        _shapes.contains(tag) ||
        const {'g', 'a', 'svg', 'use', 'switch', 'image'}.contains(tag);
    if (!renderable) return;
    if (node.props['display'] == 'none') return;
    final style = parent.derive(node.props, _vp);
    final opacity = SvgStyle._opacity(node.props['opacity']) ?? 1;
    if (opacity <= 0) return;
    final isShape = _shapes.contains(tag);
    final transform = svgParseTransform(node.attrs['transform']);

    canvas.save();
    canvas.concat(transform);
    if (!_applyClip(node, style)) {
      canvas.restore();
      return;
    }
    final layered =
        opacity < 1 &&
        !(isShape && !(_hasPaint(style.fill) && _hasPaint(style.stroke)));
    if (layered) canvas.beginLayer(opacity: opacity);
    final drawOpacity = layered ? 1.0 : opacity;
    switch (tag) {
      case 'g' || 'a':
        _children(node, style);
      case 'switch':
        for (final child in node.children) {
          if (_isRenderable(child)) {
            _draw(child, style);
            break;
          }
        }
      case 'svg':
        _nestedSvg(node, style, null);
      case 'use':
        _use(node, style);
      case 'image':
        if (style.visible) _image(node, drawOpacity);
      default:
        if (style.visible) _shape(node, style, drawOpacity);
    }
    if (layered) canvas.endLayer();
    canvas.restore();
  }

  bool _isRenderable(SvgNode node) {
    if (node.attrs.containsKey('requiredExtensions')) return false;
    return _shapes.contains(node.tag) ||
        const {'g', 'a', 'svg', 'use', 'switch', 'image'}.contains(node.tag);
  }

  static bool _hasPaint(SvgPaint p) => p is! SvgNoPaint;

  /// Nested `<svg>` or a `<symbol>` instantiated by `<use>`.
  void _nestedSvg(SvgNode node, SvgStyle style, SvgNode? use) {
    final sizeSource = use ?? node;
    final x = use == null ? _x(node.attrs['x']) : 0.0;
    final y = use == null ? _y(node.attrs['y']) : 0.0;
    var w = _length(sizeSource.attrs['width'], _vp.w);
    var h = _length(sizeSource.attrs['height'], _vp.h);
    if (use != null) {
      w ??= _length(node.attrs['width'], _vp.w);
      h ??= _length(node.attrs['height'], _vp.h);
    }
    w ??= _vp.w;
    h ??= _vp.h;
    if (w <= 0 || h <= 0) return;
    canvas.save();
    final overflow = node.props['overflow'] ?? node.attrs['overflow'];
    if (overflow != 'visible' && overflow != 'auto') {
      canvas.clip((SvgPath()..addRect(x, y, w, h)).toVectorPath());
    }
    final vb = _parseViewBox(node.attrs['viewBox']);
    if (vb != null) {
      canvas.concat(
        _viewBoxTransform(vb, node.attrs['preserveAspectRatio'], x, y, w, h),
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

  SvgNode? _ref(SvgNode node) {
    final href = node.attrs['href']?.trim();
    if (href == null || !href.startsWith('#')) return null;
    return ids[href.substring(1)];
  }

  void _use(SvgNode node, SvgStyle style) {
    final target = _ref(node);
    if (target == null || _active.contains(target)) return;
    _active.add(target);
    canvas.save();
    canvas.concat(Affine.translation(_x(node.attrs['x']), _y(node.attrs['y'])));
    if (target.tag == 'symbol') {
      if (target.props['display'] != 'none') {
        _nestedSvg(target, style.derive(target.props, _vp), node);
      }
    } else if (target.tag == 'svg') {
      _nestedSvg(target, style.derive(target.props, _vp), null);
    } else {
      _draw(target, style);
    }
    canvas.restore();
    _active.remove(target);
  }

  void _image(SvgNode node, double opacity) {
    final image = node.image;
    if (image == null) return;
    final x = _x(node.attrs['x']);
    final y = _y(node.attrs['y']);
    final w = _length(node.attrs['width'], _vp.w) ?? image.width.toDouble();
    final h = _length(node.attrs['height'], _vp.h) ?? image.height.toDouble();
    if (w <= 0 || h <= 0) return;
    final par = node.attrs['preserveAspectRatio'];
    final m = _viewBoxTransform(
      (x: 0, y: 0, w: image.width.toDouble(), h: image.height.toDouble()),
      par,
      x,
      y,
      w,
      h,
    );
    canvas.save();
    if (par != null && par.contains('slice')) {
      canvas.clip((SvgPath()..addRect(x, y, w, h)).toVectorPath());
    }
    canvas.drawImage(
      image.width,
      image.height,
      image.rgba,
      m,
      opacity: opacity,
    );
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
        var rx = _length(a['rx'], _vp.w);
        var ry = _length(a['ry'], _vp.h);
        if (rx != null && rx < 0) rx = null;
        if (ry != null && ry < 0) ry = null;
        rx ??= ry ?? 0;
        ry ??= rx;
        return SvgPath()..addRoundRect(_x(a['x']), _y(a['y']), w, h, rx, ry);
      case 'circle':
        final r = _length(a['r'], _diag) ?? 0;
        if (r <= 0) return null;
        return SvgPath()..addEllipse(_x(a['cx']), _y(a['cy']), r, r);
      case 'ellipse':
        var rx = _length(a['rx'], _vp.w);
        var ry = _length(a['ry'], _vp.h);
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

  void _shape(SvgNode node, SvgStyle style, double opacity) {
    final path = _shapePath(node);
    if (path == null || path.isEmpty) return;
    final box = path.bounds;
    final vector = path.toVectorPath();
    final fill = _resolve(style.fill, style, box);
    if (fill != null) {
      canvas.fill(
        vector,
        fill,
        rule: style.fillRule,
        opacity: opacity * style.fillOpacity,
      );
    }
    if (style.strokeWidth > 0) {
      final stroke = _resolve(style.stroke, style, box);
      if (stroke != null) {
        canvas.stroke(
          vector,
          StrokeStyle(
            width: style.strokeWidth,
            cap: style.cap,
            join: style.join,
            miterLimit: style.miterLimit,
            dashArray: style.dashes,
            dashOffset: style.dashOffset,
          ),
          stroke,
          opacity: opacity * style.strokeOpacity,
        );
      }
    }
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
        if (target != null &&
            (target.tag == 'linearGradient' ||
                target.tag == 'radialGradient')) {
          return _gradient(target, box);
        }
        return fallback == null ? null : _resolve(fallback, style, box);
    }
  }

  /// The gradient chain: [node], then what its href points to, and so on.
  List<SvgNode> _chain(SvgNode node) {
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
    final chain = _chain(node);
    String? attr(String name) {
      for (final n in chain) {
        final v = n.attrs[name];
        if (v != null) return v;
      }
      return null;
    }

    final stops = <GradientStop>[];
    final stopSource = chain.firstWhere(
      (n) => n.children.any((c) => c.tag == 'stop'),
      orElse: () => node,
    );
    var last = 0.0;
    for (final stop in stopSource.children.where((c) => c.tag == 'stop')) {
      final offset = math.max(last, _unit(_number(stop.attrs['offset']) ?? 0));
      last = offset;
      final rawColor = stop.props['stop-color']?.trim() ?? 'black';
      final VectorColor color;
      if (rawColor.toLowerCase() == 'currentcolor') {
        color = svgParseColor(stop.props['color'] ?? '') ?? VectorColor.black;
      } else {
        color = svgParseColor(rawColor) ?? VectorColor.black;
      }
      final alpha =
          color.alpha * (SvgStyle._opacity(stop.props['stop-opacity']) ?? 1);
      stops.add(GradientStop(offset, color.withAlpha(alpha)));
    }
    if (stops.isEmpty) return null;
    if (stops.length == 1) return SolidPaint(stops.single.color);

    final userSpace = attr('gradientUnits') == 'userSpaceOnUse';
    var transform = svgParseTransform(attr('gradientTransform'));
    double coord(String name, String fallback, double reference) {
      final raw = attr(name) ?? fallback;
      if (userSpace) return _length(raw, reference) ?? 0;
      return _number(raw) ?? _length(raw, 1) ?? 0;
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
    );
  }

  /// Bounds of [node]'s geometry in its own user space (without its
  /// transform), for objectBoundingBox units.
  SvgBox? _bounds(SvgNode node, Set<SvgNode> visiting) {
    if (_shapes.contains(node.tag)) return _shapePath(node)?.bounds;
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
          ).multiply(svgParseTransform(target.attrs['transform']));
          box = svgMapBox(inner, m);
        }
      }
    } else {
      for (final child in node.children) {
        if (child.props['display'] == 'none') continue;
        final inner = _bounds(child, visiting);
        if (inner == null) continue;
        box = svgUnionBox(
          box,
          svgMapBox(inner, svgParseTransform(child.attrs['transform'])),
        );
      }
    }
    visiting.remove(node);
    return box;
  }

  /// Applies [node]'s `clip-path`. False when it clips everything away.
  bool _applyClip(SvgNode node, SvgStyle style) {
    final raw = node.props['clip-path'];
    final paint = SvgPaint.parse(raw);
    if (paint is! SvgUrlPaint) return true;
    final clip = ids[paint.id];
    if (clip == null || clip.tag != 'clipPath') return true;
    var m = svgParseTransform(clip.attrs['transform']);
    if (clip.attrs['clipPathUnits'] == 'objectBoundingBox') {
      final box = _bounds(node, {});
      if (box == null) return false;
      m = m.multiply(
        Affine(box.x1 - box.x0, 0, 0, box.y1 - box.y0, box.x0, box.y0),
      );
    }
    final clipStyle = style.derive(clip.props, _vp);
    final path = SvgPath();
    var evenOdd = true;
    var any = false;
    void add(SvgNode child, SvgStyle parent, Affine base) {
      if (child.props['display'] == 'none') return;
      final s = parent.derive(child.props, _vp);
      final t = base.multiply(svgParseTransform(child.attrs['transform']));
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
      path.append(shape, t);
      any = true;
      if (s.clipRule != FillRule.evenOdd) evenOdd = false;
    }

    for (final child in clip.children) {
      add(child, clipStyle, m);
    }
    canvas.clip(
      path.toVectorPath(),
      rule: any && evenOdd ? FillRule.evenOdd : FillRule.nonZero,
    );
    return any;
  }
}
