import 'dart:typed_data';

import 'package:image_codec/shared/bitmap_source.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/csi_writer.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/icon_atlas_layout.dart';

@internal
abstract final class PackedImageWriter {
  static Map<AppIconEntry, Uint8List> pack({
    required Iterable<AppIconEntry> entries,
    required Map<String, BitmapSource> sources,
    required void Function(Map<int, int>, Uint8List) add,
  }) {
    final groups = <(int, int), Map<(bool, bool), List<AppIconEntry>>>{};
    for (final entry in entries) {
      final idiom = switch (entry.idiom) {
        AssetIdiom.iphone => CarIdiom.phone,
        AssetIdiom.ipad => CarIdiom.pad,
        _ => null,
      };
      if (idiom == null || entry.appearance != AssetAppearance.any) continue;
      final source = sources[entry.filePath];
      if (source == null ||
          source.width != entry.pixelSize ||
          source.height != entry.pixelSize) {
        continue;
      }
      groups
          .putIfAbsent((idiom, entry.scale), () => {})
          .putIfAbsent((source.opaque, CsiWriter.isGray(source.bgra)), () => [])
          .add(entry);
    }
    final links = <AppIconEntry, Uint8List>{};
    for (final MapEntry(key: (idiom, scale), value: kinds) in groups.entries) {
      // Pages are numbered across the atlases of a device and scale, in the
      // order of their names.
      var dimension = 0;
      for (final (opaque, gray) in const [
        (false, false),
        (false, true),
        (true, false),
        (true, true),
      ]) {
        final icons = kinds[(opaque, gray)];
        if (icons == null || icons.length < 2) continue;
        final layouts = layoutIconAtlases<AppIconEntry>([
          for (final icon in icons)
            (key: icon, width: icon.pixelSize, height: icon.pixelSize),
        ], scale: scale);
        for (final layout in layouts) {
          for (final (:key, :x, :y) in layout.placements) {
            links[key] = CsiWriter.packedLink(
              name: key.filePath.split(RegExp(r'[/\\]')).last,
              size: key.pixelSize,
              x: x,
              y: y,
              scale: scale,
              idiom: idiom,
              dimension: dimension,
              gray: gray,
            );
          }
          add(
            {
              CarAttribute.element: CarPart.packedElement,
              CarAttribute.part: CarPart.image,
              CarAttribute.scale: scale,
              CarAttribute.idiom: idiom,
              CarAttribute.dimension1: dimension,
            },
            CsiWriter.packedImage(
              name:
                  'ZZZZPackedAsset-$scale.${opaque ? 1 : 0}'
                  '.${gray ? 1 : 0}-gamut0',
              width: layout.width,
              height: layout.height,
              scale: scale,
              opaque: opaque,
              gray: gray,
              pixels: _draw(layout, sources, opaque: opaque, gray: gray),
            ),
          );
          dimension++;
        }
      }
    }
    return links;
  }

  /// The page's pixels, top row first. Link rectangles count from the bottom,
  /// and every icon's edge pixels repeat once around it.
  static Uint8List _draw(
    IconAtlasLayout<AppIconEntry> layout,
    Map<String, BitmapSource> sources, {
    required bool opaque,
    required bool gray,
  }) {
    final bytes = gray ? 2 : 4;
    final pixels = Uint8List(layout.width * layout.height * bytes);
    if (gray && opaque) {
      for (var i = 1; i < pixels.length; i += 2) {
        pixels[i] = 255;
      }
    }
    for (final (:key, :x, :y) in layout.placements) {
      final source = sources[key.filePath]!;
      final top = layout.height - y - source.height;
      for (var row = -1; row <= source.height; row++) {
        final sourceRow = row.clamp(0, source.height - 1) * source.width;
        var dest = ((row + top) * layout.width + x - 1) * bytes;
        for (var col = -1; col <= source.width; col++) {
          final src = (sourceRow + col.clamp(0, source.width - 1)) * 4;
          if (gray) {
            pixels[dest] = source.bgra[src];
            pixels[dest + 1] = source.bgra[src + 3];
          } else {
            pixels.setRange(dest, dest + 4, source.bgra, src);
          }
          dest += bytes;
        }
      }
    }
    return pixels;
  }
}
