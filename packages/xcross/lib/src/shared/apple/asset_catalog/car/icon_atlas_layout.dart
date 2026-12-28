import 'package:meta/meta.dart';

@internal
final class IconAtlasLayout<T> {
  IconAtlasLayout(this.width, this.height, this.placements);
  final int width;
  final int height;
  final List<({T key, int x, int y})> placements;
}

/// Lays [icons] out on atlas pages like `actool`: tallest first, a page is
/// full once its icons cover more than 18000 pixels per [scale], and each page
/// is a binary tree of free rectangles that grows right or down.
@internal
List<IconAtlasLayout<T>> layoutIconAtlases<T>(
  Iterable<({T key, int width, int height})> icons, {
  required int scale,
}) {
  final sorted = icons.indexed.toList()
    ..sort((a, b) {
      final order = b.$2.height.compareTo(a.$2.height);
      return order == 0 ? a.$1.compareTo(b.$1) : order;
    });
  for (final (_, icon) in sorted) {
    if (icon.width <= 0 || icon.height <= 0) {
      throw ArgumentError.value(icon, 'icons', 'Expected positive dimensions');
    }
  }
  final pages = <IconAtlasLayout<T>>[];
  var cursor = 0;
  while (cursor < sorted.length) {
    final first = sorted[cursor].$2;
    var root = AtlasNode(0, 0, first.width + _gap, first.height + _gap);
    final placements = <({T key, int x, int y})>[];
    var area = 0;
    while (cursor < sorted.length && area <= _pageArea * scale) {
      final icon = sorted[cursor++].$2;
      area += icon.width * icon.height;
      final width = icon.width + _gap;
      final height = icon.height + _gap;
      var node = root.find(width, height);
      if (node == null) {
        root = root.grow(width, height);
        node = root.find(width, height)!;
      }
      node.split(width, height);
      placements.add((key: icon.key, x: node.x + _gap, y: node.y + _gap));
    }
    pages.add(
      IconAtlasLayout(
        (root.width + _gap) & ~1,
        (root.height + _gap) & ~1,
        placements,
      ),
    );
  }
  return pages;
}

const _gap = 2;
const _pageArea = 18000;

@internal
final class AtlasNode {
  AtlasNode(this.x, this.y, this.width, this.height);
  final int x;
  final int y;
  final int width;
  final int height;
  AtlasNode? right;
  AtlasNode? down;
  bool used = false;

  AtlasNode? find(int w, int h) {
    if (used) return right?.find(w, h) ?? down?.find(w, h);
    return w <= width && h <= height ? this : null;
  }

  void split(int w, int h) {
    used = true;
    down = AtlasNode(x, y + h, width, height - h);
    right = AtlasNode(x + w, y, width - w, h);
  }

  /// A larger root holding this one, extended to keep the page near square.
  AtlasNode grow(int w, int h) {
    final canRight = h <= height;
    final canDown = w <= width;
    final preferRight = canRight && height >= width + w;
    final preferDown = canDown && width >= height + h;
    if (preferRight || (!preferDown && canRight)) {
      return AtlasNode(0, 0, width + w, height)
        ..used = true
        ..down = this
        ..right = AtlasNode(width, 0, w, height);
    }
    // An icon both wider and taller than the page also gets a wider row.
    final grown = canDown ? width : w;
    return AtlasNode(0, 0, grown, height + h)
      ..used = true
      ..right = this
      ..down = AtlasNode(0, height, grown, h);
  }
}
