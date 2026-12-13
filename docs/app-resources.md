---
title: App resources
description: Ship the app icon, launch screen, asset catalogs, nibs and Info.plist keys an Xcode build would, from Windows or Linux, with no actool or ibtool.
---

xcross reproduces Xcode's `actool` and `ibtool` steps in pure Dart. A bundle built on Windows or Linux carries the same app icon, launch screen, named images and colors, nibs and bundle metadata a native build does, and passes App Store Connect validation without post-processing.

> [!NOTE]
> Asset catalogs, app icons, the launch screen and nibs are compiled since xcross 2.1.0. The actool-identical `Assets.car` layout described below (name-hash identifiers, `BITMAPKEYS`, 32-byte rows, LZFSE chunks under 768 KiB, the wider image format list and per-asset skipping) ships in the next release (after 2.1.3). It is what makes App Store Connect validation and the TestFlight icon pass. 2.1.3 and earlier write an older layout.

```flow
layers | `.xcassets` | image, color, icon sets
archive | `Assets.car` | LZFSE renditions, actool layout
smartphone | Launch screen | `LaunchScreen.storyboardc`
code | `.xib` | compiled `.nib`
settings | `Info.plist` | icons, `DT*`, device family
```

```cards
package | Asset catalogs | `UIImage(named:)` and `UIColor(named:)` resolve exactly as on a Mac.
smartphone | App icon | Classic per-size or single 1024 px, dark, tinted and alternate icons.
play | Launch screen | Simple launch storyboards compile, others fall back to `UILaunchScreen`.
wrench | Never fails the build | What xcross cannot reproduce is skipped with a warning.
```

Nothing to configure. `xcross flutter build`, `xcross flutter run`, `xcross compose build` and `xcross compose run` all compile resources from the app target's build settings.

## Asset catalogs

The app target's `.xcassets` are merged and compiled into `Assets.car` the way `actool` does: actool's name-hash asset identifiers, a rendition key holding only the attributes in use, the `BITMAPKEYS` index CoreUI uses, rows aligned to 32 bytes and LZFSE chunks of at most 768 KiB, so the 1024×1024 marketing icon decodes without black bands.

```matrix
Set type | Result
Image sets | compiled, including dark, tinted and light variants
Color sets | compiled, integer components such as `"1"` read as 0-255
App icon sets | compiled, plus loose icons and `CFBundleIcons`
Symbol, data, sprite atlas | skipped with a warning
`.launchimage`, AR, texture, sticker | skipped with a warning
```

```matrix
Image format | In `Assets.car`
PNG (any bit depth, gray, palette), JPEG (EXIF orientation) | yes
GIF, BMP, TIFF, WebP, TGA, ICO | yes
HEIC, HEIF, AVIF (decoded in pure Dart; `actool` drops AVIF) | yes
Embedded ICC profile (Display P3, Adobe RGB, BT.2020, gray) | converted to sRGB like `actool`'s 8-bit rendition. LUT-based and CMYK profiles are taken as sRGB with a warning
SVG, PDF (first page) | rasterized at 1x, 2x and 3x from their point size like `actool`, plus the document itself (also with "Preserve Vector Data"). PDF text needs embedded fonts. Unsupported features (SVG `<text>`, `<foreignObject>`, animation, some filter primitives, external images; PDF text in non-embedded fonts, JPEG 2000 and JBIG2 images) are left out with one warning each
Corrupt or undecodable file, or larger than 16384 px a side or 64 megapixels | left out, warning names the file
```

An undecodable image only drops itself, not the rest of the catalog (in the next release, after 2.1.3):

```text
Asset catalog Assets.xcassets: skipping …; xcross compiles image, color and app icon sets only.
Assets.car: skipping 1 undecodable asset(s); …
```

<details>
<summary>Caching of Assets.car</summary>

Compiled catalogs are cached by a SHA-256 over the catalog model, the content of every referenced image and the writer options. Images are hashed by content, not path and mtime, because checkouts and Flutter's tooling rewrite mtimes. Two cars are kept per cache directory, so toggling between two states stays warm. The writer carries a version, so cars from older xcross releases are rebuilt. A catalog with skipped assets is not cached, so its warning shows on every build.

</details>

## App icon

```flow vertical
settings | `ASSETCATALOG_COMPILER_APPICON_NAME` | default `AppIcon`
archive | Into `Assets.car` | with the rest of the catalog
package | Loose icons | `AppIcon60x60@2x.png`, `AppIcon76x76@2x~ipad.png`
code | `Info.plist` | `CFBundleIcons`, `CFBundleIcons~ipad`
```

Both the classic per-size sets and Xcode 14+ single 1024 px icons work. For deployment targets below iOS 11, every slot is written, as `actool` does.

| Build setting                                      | Effect                                 |
| -------------------------------------------------- | -------------------------------------- |
| `ASSETCATALOG_COMPILER_APPICON_NAME`               | primary icon set, default `AppIcon`    |
| `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`    | alternate icons to include             |
| `ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS` | include every icon set as an alternate |
| `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME`   | writes `NSAccentColorName`             |
| `TARGETED_DEVICE_FAMILY`                           | writes `UIDeviceFamily`, as Xcode does |

> [!WARNING]
> A missing icon set does not fail the build. It warns `App icon set "AppIcon" (ASSETCATALOG_COMPILER_APPICON_NAME) is not in the asset catalogs; the app will show a blank icon.` Check the name if your Home Screen icon is blank.

## Launch screen

`LaunchScreen.storyboard` is compiled into `Base.lproj/LaunchScreen.storyboardc` and `UILaunchStoryboardName` is kept, as `ibtool` leaves it.

```matrix
Storyboard | Result
Solid background + at most one image view | compiled `.storyboardc`
Precompiled `.storyboardc` next to it | used as-is
Labels, several images, custom classes | `UILaunchScreen` fallback + warning
No initial view controller | blank launch screen + warning
```

That covers Flutter's default template. For anything richer, keep the storyboard simple or use a Flutter-side splash.

<details>
<summary>What happens to storyboard keys in Info.plist</summary>

iOS crashes at launch if `Info.plist` names a storyboard that is not in the bundle. Before signing, xcross checks the bundle root and every `.lproj` folder for a compiled `<name>.storyboardc`:

- `UIMainStoryboardFile` and `UISceneStoryboardFile` are kept only when compiled.
- `UILaunchStoryboardName` is kept when compiled. Otherwise it is replaced by an empty `UILaunchScreen` dictionary, unless one is already there.

Compose apps with an Xcode project get the same launch storyboard handling as Flutter: it is compiled or translated into `UILaunchScreen`. Other uncompiled storyboards in Copy Bundle Resources are skipped with a warning.

</details>

## Interface Builder files

Processed `.xib` resources, such as `google_mobile_ads`' native ad templates, are compiled to the same `.nib` `ibtool` writes. Byte for byte for:

```cards
eye | Views | views, labels, buttons, image and stack views
layers | Layout | constraints
settings | Styling | the common fonts and color spaces
```

A `.xib` using anything else ships as-is, with a build warning.

App extensions are a special case: their `NSExtensionMainStoryboard` is replaced by `NSExtensionPrincipalClass`. See [App extensions](app-extensions.md#storyboards-and-asset-catalogs).

## Info.plist and bundle metadata

```cards
settings | Versions | `$(MARKETING_VERSION)` and `$(CURRENT_PROJECT_VERSION)` from the app target, inherited by extensions.
code | Xcode keys | `DTXcode`, `DTXcodeBuild`, `DTSDKBuild`, `DTPlatformBuild`, `DTCompiler` from the installed SDK.
archive | PkgInfo | written as Xcode does.
package | Resource bundles | SwiftPM plugin bundles such as privacy manifests, with Xcode's bundle `Info.plist`.
```

<details>
<summary>SwiftPM resource bundles in detail</summary>

- Each declared resource is copied from its source. A linked top-level resource such as SDWebImage's `PrivacyInfo.xcprivacy` becomes a real file, while links nested inside a copied directory stay links.
- Only the bundles of targets linked into the app are embedded.
- Every bundle gets Xcode's `Info.plist`: `BNDL`, `<package identity>.<target>.resources`, the package's own `MinimumOSVersion`.
- Package checkouts keep the repository's line endings even where Git's `core.autocrlf` is on, as on a Mac.

</details>

At sign time xcross also edits the built `Info.plist`, never your source: `CFBundleIdentifier`, bundle-id-derived `CFBundleURLSchemes` and `AppGroupId`. See [Bundle identity](bundle-identity.md#what-gets-rewritten).

> [!TIP]
> If `DTXcode` is missing, your SDK predates this feature. Run `xcross sdk install` once. See [Darwin SDK](darwin-sdk.md).

## Limits

> [!NOTE]
> Flutter's `AppDelegate.swift` and `SceneDelegate.swift` from the project are not compiled. xcross builds its own Runner shim.

> [!NOTE]
> An app extension's own `.xcassets` are skipped with a warning. The main app's catalogs are handled as described here.

## Troubleshooting

<details>
<summary>The app icon is blank on the Home Screen</summary>

Look for `App icon "…" has no usable iPhone or iPad image` or `is not in the asset catalogs` in the build output. Check `ASSETCATALOG_COMPILER_APPICON_NAME` matches the set's folder name and that the build printed no `Assets.car: skipping` warning for the icon.

</details>

<details>
<summary>The launch screen is plain white or differs from Xcode</summary>

The storyboard has more than a background and one image, so xcross used `UILaunchScreen`. The build printed a warning naming it. Simplify the storyboard, or ship a precompiled `LaunchScreen.storyboardc` next to it.

</details>

<details>
<summary>UIImage(named:) returns nil</summary>

The image set was skipped. Search the build output for `Asset catalog` and `Assets.car: skipping` warnings. Re-export the file, or convert it to PNG.

</details>

<details>
<summary>Accent color is not applied</summary>

`Accent color "…" (ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME) is not in the asset catalogs; NSAccentColorName is not set.` Add a color set with that exact name.

</details>

## Related

```cards
lock | Entitlements | The other half of what a bundle carries. | entitlements.md
shield | Code signing | Sealing resources into CodeResources. | code-signing.md
layers | App extensions | Extension storyboards and catalogs. | app-extensions.md
download | Darwin SDK | Where the `DT*` keys come from. | darwin-sdk.md
```
