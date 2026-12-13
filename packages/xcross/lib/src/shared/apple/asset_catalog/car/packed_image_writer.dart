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
    final groups = <(int, int), List<AppIconEntry>>{};
    for (final entry in entries) {
      final idiom = switch (entry.idiom) {
        AssetIdiom.iphone => CarIdiom.phone,
        AssetIdiom.ipad => CarIdiom.pad,
        _ => null,
      };
      if (idiom == null || entry.appearance != AssetAppearance.any) continue;
      final source = sources[entry.filePath];
      if (source == null ||
          !source.opaque ||
          source.width != entry.pixelSize ||
          source.height != entry.pixelSize ||
          !CsiWriter.isGray(source.bgra)) {
        continue;
      }
      groups.putIfAbsent((idiom, entry.scale), () => []).add(entry);
    }
    final links = <AppIconEntry, Uint8List>{};
    for (final MapEntry(key: (idiom, scale), value: icons) in groups.entries) {
      if (icons.length < 2) continue;
      final layouts = layoutIconAtlases<AppIconEntry>([
        for (final icon in icons)
          (key: icon, width: icon.pixelSize, height: icon.pixelSize),
      ]);
      for (final (dimension, layout) in layouts.indexed) {
        final pixels = Uint8List(layout.width * layout.height * 2);
        for (var i = 1; i < pixels.length; i += 2) {
          pixels[i] = 255;
        }
        for (final (:key, :x, :y) in layout.placements) {
          final source = sources[key.filePath]!;
          final top = layout.height - y - source.height;
          var src = 0;
          for (var row = 0; row < source.height; row++) {
            var dest = ((row + top) * layout.width + x) * 2;
            for (var col = 0; col < source.width; col++) {
              pixels[dest] = source.bgra[src];
              src += 4;
              dest += 2;
            }
          }
          links[key] = CsiWriter.packedLink(
            name: key.filePath.split(RegExp(r'[/\\]')).last,
            size: key.pixelSize,
            x: x,
            y: y,
            scale: scale,
            idiom: idiom,
            dimension: dimension,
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
            name: 'ZZZZPackedAsset-$scale.1.1-gamut0',
            width: layout.width,
            height: layout.height,
            scale: scale,
            grayAlpha: pixels,
          ),
        );
      }
    }
    return links;
  }
}
