import 'dart:typed_data';

import 'package:image_codec/shared/bitmap_source.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/csi_writer.dart';
import 'package:xcross/src/shared/apple/asset_catalog/car/packed_image_writer.dart';

import 'lzfse_writer_test.dart';

void main() {
  for (final dimension in [0, 2]) {
    test(
      'link stores a terminated sparse key for page $dimension and no pixels',
      () {
        final bytes = CsiWriter.packedLink(
          name: 'a',
          size: 29,
          x: 61,
          y: 2,
          scale: 1,
          idiom: 2,
          dimension: dimension,
          gray: true,
        );
        final data = ByteData.sublistView(bytes);
        int word(int offset) => data.getUint32(offset, Endian.little);
        expect(word(36), 1003);
        expect(word(180), 0);
        expect(bytes.length, 184 + word(168));
        expect(word(248), 0x3f2);
        expect(bytes.sublist(256, 260), 'KLNI'.codeUnits);
        expect([for (var i = 264; i < 280; i += 4) word(i)], [61, 2, 29, 29]);
        final key = [
          1,
          9,
          2,
          181,
          if (dimension != 0) ...[8, dimension],
          12,
          1,
          15,
          2,
          0,
          0,
        ];
        expect(word(282), key.length * 2);
        expect([
          for (var i = 0; i < key.length; i++)
            data.getUint16(286 + 2 * i, Endian.little),
        ], key);
        expect(word(286 + key.length * 2), 0x3ec);
      },
    );
  }
  test('GA8 atlas stores top-down pixels at bottom-origin link rectangles', () {
    const icons = [
      AppIconEntry(filePath: 'a', size: 29, idiom: AssetIdiom.iphone),
      AppIconEntry(filePath: 'b', size: 20, idiom: AssetIdiom.iphone),
      AppIconEntry(filePath: 'color', size: 20, idiom: AssetIdiom.iphone),
    ];
    final sources = {
      for (final icon in icons)
        icon.filePath: BitmapSource(
          width: icon.pixelSize,
          height: icon.pixelSize,
          opaque: true,
          bgra: Uint8List.fromList([
            for (var y = 0; y < icon.pixelSize; y++)
              for (var x = 0; x < icon.pixelSize; x++) ...[
                y,
                y,
                if (icon.filePath == 'color') 255 else y,
                255,
              ],
          ]),
        ),
    };
    final atlases = <Uint8List>[];
    final links = PackedImageWriter.pack(
      entries: icons,
      sources: sources,
      add: (key, csi) {
        expect(key, {1: 9, 2: 181, 8: 0, 12: 1, 15: 1});
        atlases.add(csi);
      },
    );
    expect(links.keys, unorderedEquals(icons.take(2)));
    final atlas = atlases.single;
    final header = ByteData.sublistView(atlas);
    int word(int offset) => header.getUint32(offset, Endian.little);
    expect(word(36), 1004);
    expect(word(24), 0x47413820);
    expect(word(168), 68);
    expect(word(260), 4);
    final stride = word(248);
    final pixels = LzfseTestDecoder.decode(atlas.sublist(268));
    for (final icon in links.keys) {
      final link = ByteData.sublistView(links[icon]!);
      final x = link.getUint32(264, Endian.little);
      final top =
          word(16) - link.getUint32(268, Endian.little) - icon.pixelSize;
      for (var row = 0; row < icon.pixelSize; row++) {
        final offset = (top + row) * stride + x * 2;
        expect(pixels.sublist(offset, offset + icon.pixelSize * 2), [
          for (var i = 0; i < icon.pixelSize; i++) ...[row, 255],
        ]);
      }
    }
  });
}
