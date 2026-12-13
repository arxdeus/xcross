# actool SVG reference renders

`<name>.svg` is the source, `<name>@{1,2,3}x.png` is what Xcode's `actool`
(CoreSVG) produced for it, extracted from the compiled `Assets.car` with
`tool/coreui_verify` (catalog compiled with `xcrun actool --compile out
--platform iphoneos --minimum-deployment-target 13.0 --target-device iphone`).

| Files | Source | License |
| --- | --- | --- |
| `feather-*` | Feather 4.29.2 | MIT, (c) Cole Bemis |
| `hero-*` | Heroicons 2.2.0 (24/outline) | MIT, (c) Tailwind Labs |
| `ms-*` | Material Symbols, `@material-symbols/svg-400` (outlined) | Apache-2.0, (c) Google |
| `inkscape-badge`, `illustrator-logo`, `figma-card` | written for xcross in the export style of each tool | same as xcross |
