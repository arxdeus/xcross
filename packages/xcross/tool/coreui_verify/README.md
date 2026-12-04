# coreui_verify

macOS-only developer tool that proves whether an `Assets.car` renders
correctly through Apple's own CoreUI (the private framework UIKit uses at
runtime), and compares every rendition with the source `.xcassets`.

What it checks:

- `assetutil --info <car>`: must exit 0, print no errors and return JSON.
- `CUICatalog initWithURL:error:` must load the car.
- `allImageNames` / `imagesWithName:`: every variant decodes to a
  `CGImage` (multisize icon sets are listed with their size table).
- Per image set entry: `imageWithName:scaleFactor:deviceIdiom:` finds the
  right scale and renders (RGBA8 premultiplied sRGB) the same pixels as the
  source PNG.
- Per app icon entry: `iconImageWithName:...desiredSize:` (the
  `CUINamedMultisizeImageSet` lookup springboard uses) for each idiom, size
  and scale; size and pixels must match the source.
- Per color set entry: `colorWithName:displayGamut:deviceIdiom:` components.

Problems are classified as `missing`, `missing-icon`, `wrong-size`,
`wrong-scale`, `row-skew`, `wrong-colors`, `decode`, `assetutil`, `load`.

## Run

```sh
cd packages/xcross
tool/coreui_verify/run.sh path/to/Assets.car \
  --source path/to/Assets.xcassets \
  --png-dir /tmp/car-png \
  --json /tmp/car-report.json \
  --tolerance 2
```

`run.sh` compiles `main.m` with clang (`-F/System/Library/PrivateFrameworks
-framework CoreUI`) into `$TMPDIR/xcross-coreui-verify` on first use. Exit
code 0 means no problems, 1 means problems (listed on stderr and in the
JSON), 2 means usage error or CoreUI unavailable.

The default tolerance (2 per channel) absorbs premultiplied-alpha rounding:
actool itself differs from the source PNG by 1 on translucent pixels.

## Round trip test

```sh
cd packages/xcross
XCROSS_COREUI_VERIFY=1 XCROSS_COREUI_KEEP=/tmp/coreui-rt \
  dart test test/apple/asset_catalog/car/coreui_roundtrip_test.dart
```

Builds a catalog with gradient icon artwork at every legacy Flutter AppIcon
size (29/58/87/167 px included), a translucent odd-width image set and a
color set, compiles it with actool (control) and with the xcross writer, and
runs the verifier on both. Skipped unless on macOS with the env var set.
