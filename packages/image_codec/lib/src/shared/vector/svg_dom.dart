// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:xml/xml.dart';

/// Deepest element nesting accepted; rendering recurses per level.
@internal
const svgMaxDepth = 256;

/// An element of a parsed SVG document.
@internal
final class SvgNode {
  SvgNode(this.tag, this.attrs, this.props, this.parent);

  /// Builds the tree under [element], collecting ids and <style> text.
  /// Returns null when elements nest deeper than [svgMaxDepth].
  static SvgNode? build(
    XmlElement element,
    Map<String, SvgNode> ids,
    List<String> styles, [
    SvgNode? parent,
    int depth = 0,
  ]) {
    if (depth > svgMaxDepth) return null;
    final attrs = <String, String>{};
    for (final attribute in element.attributes) {
      final name = attribute.name;
      final local = name.local;
      if (name.prefix == 'xml' && local == 'space') continue;
      if (local == 'href' && name.prefix != null) {
        attrs.putIfAbsent(local, () => attribute.value);
      } else {
        attrs[local] = attribute.value;
      }
    }
    final props = <String, String>{
      for (final entry in attrs.entries)
        if (svgPresentationAttributes.contains(entry.key))
          entry.key: entry.value.trim(),
    };
    final node = SvgNode(element.localName, attrs, props, parent);
    final id = attrs['id']?.trim();
    if (id != null && id.isNotEmpty) ids.putIfAbsent(id, () => node);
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
      final built = SvgNode.build(child, ids, styles, node, depth + 1);
      if (built == null) return null;
      node.children.add(built);
    }
    return node;
  }

  final String tag;
  final Map<String, String> attrs;

  /// Specified style properties: presentation attributes, then CSS rules,
  /// then the `style` attribute (with `!important` cascading on top).
  final Map<String, String> props;
  final SvgNode? parent;
  final List<SvgNode> children = [];

  /// Decoded `<image>` pixels.
  ({int width, int height, Uint8List rgba})? image;

  /// A parsed SVG document embedded by an `<image>`.
  Object? embedded;

  List<SvgNode> get siblings => parent?.children ?? [this];

  List<String> get classes => (attrs['class'] ?? '')
      .split(RegExp(r'\s+'))
      .where((c) => c.isNotEmpty)
      .toList();
}

/// Properties that may be given as presentation attributes or in CSS.
@internal
const svgPresentationAttributes = {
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
  'overflow',
  'clip-path',
  'clip-rule',
  'stop-color',
  'stop-opacity',
  'mask',
  'mask-type',
  'filter',
  'flood-color',
  'flood-opacity',
  'lighting-color',
  'marker',
  'marker-start',
  'marker-mid',
  'marker-end',
  'paint-order',
  'vector-effect',
  'transform',
  'transform-origin',
  'transform-box',
  'mix-blend-mode',
  'isolation',
  'color-interpolation-filters',
};

// --- CSS ------------------------------------------------------------------

@internal
typedef SvgCssTest = bool Function(SvgNode node);

@internal
final class SvgCssCompound {
  final List<SvgCssTest> tests = [];
  int specificity = 0;

  bool matches(SvgNode node) => tests.every((t) => t(node));
}

/// A complex selector: compounds joined by combinators.
@internal
final class SvgCssSelector {
  SvgCssSelector(this.parts, this.combinators)
    : specificity = parts.fold(0, (s, p) => s + p.specificity);

  final List<SvgCssCompound> parts;

  /// `' '`, `'>'`, `'+'` or `'~'` between parts[i] and parts[i + 1].
  final List<String> combinators;
  final int specificity;

  bool matches(SvgNode node) => _match(parts.length - 1, node);

  bool _match(int i, SvgNode node) {
    if (!parts[i].matches(node)) return false;
    if (i == 0) return true;
    switch (combinators[i - 1]) {
      case '>':
        final p = node.parent;
        return p != null && _match(i - 1, p);
      case '+':
        final s = node.siblings;
        final k = s.indexOf(node);
        return k > 0 && _match(i - 1, s[k - 1]);
      case '~':
        final s = node.siblings;
        final k = s.indexOf(node);
        for (var j = k - 1; j >= 0; j--) {
          if (_match(i - 1, s[j])) return true;
        }
        return false;
      default:
        for (var a = node.parent; a != null; a = a.parent) {
          if (_match(i - 1, a)) return true;
        }
        return false;
    }
  }
}

@internal
final class SvgCssRule {
  SvgCssRule(this.selector, this.order, this.normal, this.important);

  final SvgCssSelector selector;
  final int order;
  final Map<String, String> normal;
  final Map<String, String> important;
}

@internal
final class SvgCssParser {
  SvgCssParser(this.s);

  final String s;
  int i = 0;

  static final _ident = RegExp(r'-?[_a-zA-Z\u00A0-\uFFFF][-\w\u00A0-\uFFFF]*');

  bool get done => i >= s.length;

  String? ident() {
    final m = _ident.matchAsPrefix(s, i);
    if (m == null) return null;
    i = m.end;
    return m[0];
  }

  bool skipWs() {
    final start = i;
    while (!done && ' \t\n\r\f'.contains(s[i])) {
      i++;
    }
    return i > start;
  }

  /// A selector list, or null when anything in it is unsupported.
  List<SvgCssSelector>? list() {
    final result = <SvgCssSelector>[];
    while (true) {
      skipWs();
      final sel = complex();
      if (sel == null) return null;
      result.add(sel);
      skipWs();
      if (done || s[i] == ')') return result;
      if (s[i] != ',') return null;
      i++;
    }
  }

  SvgCssSelector? complex() {
    final parts = <SvgCssCompound>[];
    final combinators = <String>[];
    while (true) {
      final c = compound();
      if (c == null) return null;
      parts.add(c);
      final ws = skipWs();
      if (done || s[i] == ',' || s[i] == ')') break;
      if ('>+~'.contains(s[i])) {
        combinators.add(s[i]);
        i++;
        skipWs();
      } else if (ws) {
        combinators.add(' ');
      } else {
        return null;
      }
    }
    return SvgCssSelector(parts, combinators);
  }

  SvgCssCompound? compound() {
    final c = SvgCssCompound();
    var any = false;
    if (!done && s[i] == '*') {
      i++;
      any = true;
    } else {
      final tag = ident();
      if (tag != null) {
        c.tests.add((n) => n.tag == tag);
        c.specificity += 1;
        any = true;
      }
    }
    while (!done) {
      final ch = s[i];
      if (ch == '#') {
        i++;
        final id = ident();
        if (id == null) return null;
        c.tests.add((n) => n.attrs['id'] == id);
        c.specificity += 10000;
      } else if (ch == '.') {
        i++;
        final cls = ident();
        if (cls == null) return null;
        c.tests.add((n) => n.classes.contains(cls));
        c.specificity += 100;
      } else if (ch == '[') {
        final test = attribute();
        if (test == null) return null;
        c.tests.add(test);
        c.specificity += 100;
      } else if (ch == ':') {
        if (!pseudo(c)) return null;
      } else {
        break;
      }
      any = true;
    }
    return any ? c : null;
  }

  SvgCssTest? attribute() {
    i++;
    skipWs();
    final name = ident();
    if (name == null) return null;
    final local = name.contains('|') ? name.split('|').last : name;
    skipWs();
    if (done) return null;
    if (s[i] == ']') {
      i++;
      return (n) => n.attrs.containsKey(local);
    }
    var op = '=';
    if (s[i] != '=') {
      op = s[i];
      i++;
      if (done || s[i] != '=') return null;
    }
    i++;
    skipWs();
    String? value;
    if (!done && (s[i] == '"' || s[i] == "'")) {
      final q = s[i];
      final end = s.indexOf(q, i + 1);
      if (end < 0) return null;
      value = s.substring(i + 1, end);
      i = end + 1;
    } else {
      final m = RegExp(r'[^\]\s]+').matchAsPrefix(s, i);
      if (m == null) return null;
      value = m[0]!;
      i = m.end;
    }
    skipWs();
    var insensitive = false;
    if (!done && (s[i] == 'i' || s[i] == 'I')) {
      insensitive = true;
      i++;
      skipWs();
    }
    if (done || s[i] != ']') return null;
    i++;
    final v = insensitive ? value.toLowerCase() : value;
    return (n) {
      var a = n.attrs[local];
      if (a == null) return false;
      if (insensitive) a = a.toLowerCase();
      return switch (op) {
        '~' => a.split(RegExp(r'\s+')).contains(v),
        '|' => a == v || a.startsWith('$v-'),
        '^' => v.isNotEmpty && a.startsWith(v),
        r'$' => v.isNotEmpty && a.endsWith(v),
        '*' => v.isNotEmpty && a.contains(v),
        _ => a == v,
      };
    };
  }

  String? argument() {
    if (done || s[i] != '(') return null;
    var depth = 0;
    final start = i + 1;
    for (; i < s.length; i++) {
      if (s[i] == '(') depth++;
      if (s[i] == ')') {
        depth--;
        if (depth == 0) {
          i++;
          return s.substring(start, i - 1);
        }
      }
    }
    return null;
  }

  bool pseudo(SvgCssCompound c) {
    i++;
    if (!done && s[i] == ':') return false;
    final name = ident()?.toLowerCase();
    if (name == null) return false;
    int index(SvgNode n) => n.siblings.indexOf(n);
    List<SvgNode> ofType(SvgNode n) =>
        n.siblings.where((x) => x.tag == n.tag).toList();
    SvgCssTest? test;
    switch (name) {
      case 'first-child':
        test = (n) => index(n) == 0;
      case 'last-child':
        test = (n) => index(n) == n.siblings.length - 1;
      case 'only-child':
        test = (n) => n.siblings.length == 1;
      case 'first-of-type':
        test = (n) => ofType(n).first == n;
      case 'last-of-type':
        test = (n) => ofType(n).last == n;
      case 'only-of-type':
        test = (n) => ofType(n).length == 1;
      case 'root':
        test = (n) => n.parent == null;
      case 'empty':
        test = (n) => n.children.isEmpty;
      case 'nth-child' ||
          'nth-last-child' ||
          'nth-of-type' ||
          'nth-last-of-type':
        final arg = argument();
        final nth = arg == null ? null : _nth(arg);
        if (nth == null) return false;
        test = (n) {
          final list = name.contains('of-type') ? ofType(n) : n.siblings;
          var k = list.indexOf(n) + 1;
          if (name.contains('last')) k = list.length - k + 1;
          return nth(k);
        };
      case 'not' || 'is' || 'where' || 'matches':
        final arg = argument();
        if (arg == null) return false;
        final inner = SvgCssParser(arg).list();
        if (inner == null) return false;
        if (name != 'where') {
          c.specificity += inner.fold(
            0,
            (m, sel) => sel.specificity > m ? sel.specificity : m,
          );
        }
        final negate = name == 'not';
        c.tests.add((n) => inner.any((sel) => sel.matches(n)) != negate);
        return true;
      default:
        // Dynamic and unknown pseudo-classes (:hover, ...) never match.
        if (!done && s[i] == '(') argument();
        test = (n) => false;
    }
    c.tests.add(test);
    c.specificity += 100;
    return true;
  }

  static bool Function(int)? _nth(String source) {
    final t = source.replaceAll(RegExp(r'\s+'), '').toLowerCase();
    if (t == 'odd') return (k) => k.isOdd;
    if (t == 'even') return (k) => k.isEven;
    final plain = int.tryParse(t);
    if (plain != null) return (k) => k == plain;
    final m = RegExp(r'^([+-]?\d*)n([+-]\d+)?$').firstMatch(t);
    if (m == null) return null;
    final aText = m[1]!;
    final a = aText.isEmpty || aText == '+'
        ? 1
        : aText == '-'
        ? -1
        : int.parse(aText);
    final b = m[2] == null ? 0 : int.parse(m[2]!);
    return (k) {
      if (a == 0) return k == b;
      final d = k - b;
      return d % a == 0 && d ~/ a >= 0;
    };
  }
}

/// Splits declarations into normal and `!important` ones.
(Map<String, String>, Map<String, String>) _declarations(String source) {
  final normal = <String, String>{};
  final important = <String, String>{};
  for (final decl in source.split(';')) {
    final colon = decl.indexOf(':');
    if (colon < 0) continue;
    final key = decl.substring(0, colon).trim().toLowerCase();
    var value = decl.substring(colon + 1).trim();
    final imp = RegExp(r'\s*!\s*important\s*$', caseSensitive: false);
    final isImportant = imp.hasMatch(value);
    value = value.replaceFirst(imp, '');
    if (key.isEmpty || value.isEmpty) continue;
    (isImportant ? important : normal)[key] = value;
  }
  return (normal, important);
}

List<SvgCssRule> _parseCss(String source) {
  final rules = <SvgCssRule>[];
  final text = source
      .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
      .replaceAll('<!--', '')
      .replaceAll('-->', '');
  var order = 0;
  var i = 0;
  while (i < text.length) {
    final open = text.indexOf('{', i);
    final semi = text.indexOf(';', i);
    if (open < 0) break;
    final prelude = text.substring(i, open).trim();
    if (prelude.startsWith('@') && semi >= 0 && semi < open) {
      // A statement at-rule such as @import or @charset.
      i = semi + 1;
      continue;
    }
    var depth = 0;
    var end = open;
    for (; end < text.length; end++) {
      if (text[end] == '{') depth++;
      if (text[end] == '}') {
        depth--;
        if (depth == 0) break;
      }
    }
    final body = text.substring(open + 1, end.clamp(open + 1, text.length));
    i = end + 1;
    // @media, @font-face, @supports, @keyframes, ... are ignored.
    if (prelude.startsWith('@')) continue;
    final selectors = SvgCssParser(prelude).list();
    if (selectors == null) continue;
    final (normal, important) = _declarations(body);
    for (final selector in selectors) {
      rules.add(SvgCssRule(selector, order++, normal, important));
    }
  }
  return rules..sort((a, b) {
    final bySpecificity = a.selector.specificity.compareTo(
      b.selector.specificity,
    );
    return bySpecificity != 0 ? bySpecificity : a.order.compareTo(b.order);
  });
}

/// Applies the CSS in [styleSheets] and every `style` attribute to the
/// props of [root] and its descendants.
@internal
void svgApplyCss(SvgNode root, String styleSheets) {
  final rules = _parseCss(styleSheets);
  void visit(SvgNode node) {
    final matched = [
      for (final rule in rules)
        if (rule.selector.matches(node)) rule,
    ];
    final style = node.attrs['style'];
    final (inlineNormal, inlineImportant) = style == null
        ? (const <String, String>{}, const <String, String>{})
        : _declarations(style);
    for (final rule in matched) {
      node.props.addAll(rule.normal);
    }
    node.props.addAll(inlineNormal);
    for (final rule in matched) {
      node.props.addAll(rule.important);
    }
    node.props.addAll(inlineImportant);
    for (final child in node.children) {
      visit(child);
    }
  }

  visit(root);
}
