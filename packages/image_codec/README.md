# image_codec

Pure-Dart image decoding used by [xcross](https://github.com/arxdeus/xcross)
for its native asset catalog compiler: SVG and PDF rasterization, HEIC, HEIF
and AVIF decoding, and ICC color conversion to sRGB. No native code, so it runs
on any host.

## Install

```sh
dart pub add image_codec
```

## Usage

Every decoder takes the file bytes and a path used in error and warning
messages. Results are `BitmapSource`s: premultiplied BGRA pixels in sRGB.

```dart
import 'dart:io';
import 'package:image_codec/shared/bitmap_source.dart';
import 'package:image_codec/shared/heif/heif_decoder.dart';
import 'package:image_codec/shared/vector/pdf_image.dart';
import 'package:image_codec/shared/vector/svg_image.dart';
import 'package:image_codec/shared/vector/vector_image.dart';

void main() {
  void warn(String message) => stderr.writeln('warning: $message');

  // Raster: PNG, JPEG, GIF, BMP, TIFF, WebP, TGA, ICO, HEIC, HEIF, AVIF.
  const photo = 'photo.heic';
  final bitmap = BitmapSource.decode(
    File(photo).readAsBytesSync(),
    photo,
    onWarning: warn,
  );
  print('${bitmap.width}x${bitmap.height} opaque: ${bitmap.opaque}');

  // HEIF family directly.
  final bytes = File('image.avif').readAsBytesSync();
  if (HeifDecoder.sniff(bytes)) {
    final avif = HeifDecoder.decode(bytes, 'image.avif');
    print('${avif.width}x${avif.height}');
  }

  // Vector: size in points, rasterized per scale.
  final VectorImage icon = SvgImage.parse(
    File('icon.svg').readAsBytesSync(),
    'icon.svg',
    onWarning: warn,
  );
  final at3x = icon.rasterize(3);
  print('${icon.width}pt -> ${at3x.width}px');

  final pdf = PdfImage.parse(
    File('logo.pdf').readAsBytesSync(),
    'logo.pdf',
    onWarning: warn,
  );
  print(pdf.rasterize(2).height);
}
```

## Formats

| Format | Library | Supported |
| --- | --- | --- |
| PNG, JPEG, GIF, BMP, TIFF, WebP, TGA, ICO | `BitmapSource` | via `package:image`, EXIF orientation, ICC profiles to sRGB |
| HEIC / HEIF | `HeifDecoder` | pure-Dart HEVC intra decoder; grids, alpha, `irot`/`imir`/`clap`, `iovl`, gain-map base image, PQ/HLG to SDR, ICC |
| AVIF | `HeifDecoder` | pure-Dart AV1 decoder, same container features as HEIF |
| SVG | `SvgImage` | renders like Xcode `actool` (CoreSVG): gradients in Generic RGB, filters dropped |
| PDF | `PdfImage` | first page; paths, shadings 1-7, soft masks, blend modes, patterns, images, text with embedded fonts |

Features that cannot be drawn, such as SVG `<text>` or PDF text in fonts that
are not embedded, are skipped and reported through `onWarning`.

## Limits

- Images larger than 16384 px on a side or 64 megapixels are rejected.
- Corrupt or unsupported input throws a `FormatException` naming the file.

## API surface

| Type | Role |
| --- | --- |
| `BitmapSource` | Decoded pixels, `decode`, `fromImage`, `extensionOf`, `isHeif` |
| `VectorImage` | Point-sized vector image with `rasterize(scale)` |
| `SvgImage` / `PdfImage` | SVG and PDF parsers returning a `VectorImage` |
| `HeifDecoder` | HEIC, HEIF and AVIF `sniff` and `decode` |

Dependencies: `archive`, `image`, `meta`, `xml`.

## License

[AGPL-3.0](LICENSE).

## Related

Part of the [xcross](https://github.com/arxdeus/xcross) monorepo.
