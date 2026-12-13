import 'package:meta/meta.dart';

@internal
final class IconAtlasLayout<T> {
  IconAtlasLayout(this.width, this.height, this.placements);
  final int width;
  final int height;
  final List<({T key, int x, int y})> placements;
}

@internal
List<IconAtlasLayout<T>> layoutIconAtlases<T>(
  Iterable<({T key, int width, int height})> icons,
) {
  const gap = 2;
  const stripLimit = 448;
  final sorted = icons.indexed.toList()
    ..sort((a, b) {
      final order = b.$2.height.compareTo(a.$2.height);
      return order == 0 ? a.$1.compareTo(b.$1) : order;
    });
  final pages = <IconAtlasLayout<T>>[];
  var cursor = 0;
  while (cursor < sorted.length) {
    final placements = <({T key, int x, int y})>[];
    var strip = 0;
    var width = 0;
    var x = gap;
    var y = gap;
    var bottom = gap;
    while (cursor < sorted.length) {
      final icon = sorted[cursor].$2;
      if (icon.width <= 0 || icon.height <= 0) {
        throw ArgumentError.value(
          icon,
          'icons',
          'Expected positive dimensions',
        );
      }
      final span = (icon.width + gap * 2 + 31) & ~31;
      if (placements.isNotEmpty && strip + span >= stripLimit) break;
      strip += span;
      if (placements.length >= 2 && x + icon.width + gap > width) {
        x = gap;
        y = bottom;
      }
      placements.add((key: icon.key, x: x, y: y));
      x += icon.width + gap;
      if (x > width) width = x;
      final edge = y + icon.height + gap;
      if (edge > bottom) bottom = edge;
      cursor++;
    }
    pages.add(IconAtlasLayout(width & ~1, bottom & ~1, placements));
  }
  return pages;
}
