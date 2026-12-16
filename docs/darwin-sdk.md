---
title: Darwin SDK
description: Turn an Xcode.xip into a private iOS SDK, once, without installing Xcode or macOS.
---

iOS headers, frameworks and Swift module interfaces only ship inside Xcode. xcross reads them straight out of the archive, once, and turns them into a Swift SDK bundle your Linux or Windows Swift toolchain can build against.

> [!WARNING]
> **Apple SDK license:** The [Xcode and Apple SDKs Agreement](https://www.apple.com/legal/sla/docs/xcode.pdf) (sections 2.5 and 2.7) prohibits installing or using the iOS SDK on non-Apple-branded hardware. Extracting the SDK from Xcode does not remove this restriction. Review the terms that apply to your Xcode version before running `xcross sdk install`.

```flow
archive | Xcode.xip | from xcodereleases.com
package | xar → pbzx → cpio | pure-Dart readers
wrench | Patch | headers, `.tbd` stubs, metadata
layers | Darwin SDK bundle | `xcross-darwin.artifactbundle`
cpu | Swift + LLVM | build for iOS
```

```cards
download | No Xcode, no Mac | The archive is decoded in Dart. No `xar`, `xz` or `cpio` binaries needed.
shield | Safe replace | A new SDK is staged next to the old one and only swapped in once it validates.
layers | Shared | One install serves Flutter, Compose, SwiftPM packages and the `xcrun` shim.
lock | Stays private | Apple-licensed. It lives in your config directory, never in the repo.
```

## Install

```powershell tab="Windows"
xcross sdk install C:\Downloads\Xcode.xip
```

```sh tab="Linux"
xcross sdk install ~/Downloads/Xcode.xip
```

```sh tab="macOS"
xcross sdk install /Applications/Xcode.app
```

Runs once per Xcode archive and is shared by Flutter and Compose builds. Re-running replaces the old SDK. On macOS you can point it at an installed `Xcode.app` instead of a `.xip` (xcross checks that `Contents/Developer` exists).

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross sdk install ~/Downloads/Xcode_27.0.xip</div>

```text
Verifying archive
Extracting Darwin SDK
Patching clang builtin headers
Copying Swift compatibility resources
Writing Swift SDK metadata
Installed Darwin Swift SDK (… entries) at ~/.config/xcross/swift-sdks/xcross-darwin.artifactbundle
```

</div>

```sh
xcross sdk clean   # remove the SDK and any leftover backup or staging copies
```

> [!IMPORTANT]
> The SDK is patched for your **current Swift toolchain**. Change Swift, re-run `sdk install`. Xcode 27 SDKs need Swift **6.4+** on Linux and Windows, and `sdk install` checks this before the long extraction.

## Where it lives

| Host    | Path                                                                           |
| ------- | ------------------------------------------------------------------------------ |
| Windows | `%APPDATA%\xcross\swift-sdks\xcross-darwin.artifactbundle`                     |
| Linux   | `${XDG_CONFIG_HOME:-~/.config}/xcross/swift-sdks/xcross-darwin.artifactbundle` |
| macOS   | `${XDG_CONFIG_HOME:-~/.config}/xcross/swift-sdks/xcross-darwin.artifactbundle` |

Set `roots.darwinSdk` in the [configuration](configuration.md) to use a bundle somewhere else, for example on a bigger disk.

> [!WARNING]
> Use a full `Xcode.xip`, not Command Line Tools. Never redistribute the extracted SDK.

## What `sdk install` does

```steps
Check Swift | | A `swift` must be on `PATH`, meet the host floor (6.4 on Linux and Windows) and ship a sibling `clang`.
Check the pairing by file name | | `Xcode_27.0_beta.xip` names Xcode 27, which needs Swift 6.4. Renamed downloads are only a hint.
Verify the archive | | Reads the XAR header and table of contents and requires a `Content` entry. Fast, and before anything is deleted.
Extract into a staging sibling | | `xcross-darwin.artifactbundle.staging-*`, so publishing is a same-volume rename.
Patch and stamp | | Clang builtin headers, Swift compatibility resources, `info.json`, `swift-sdk.json`, `toolset.json`.
Re-check and validate | | The Xcode version is read again from the real `iPhoneOS<N>.sdk`. An incomplete bundle is rejected.
Swap | | The old SDK moves to `.previous`, the new one takes its place, the backup is removed.
```

If anything fails before the swap, your working SDK stays installed. An interrupted swap is restored on the next run.

<details>
<summary>What gets extracted</summary>

Only the iOS subset Swift's cross-SDK protocol needs, not the whole of Xcode:

- `iPhoneOS.platform` and `iPhoneSimulator.platform`: `Developer/SDKs`, `Library/Frameworks`, `Library/PrivateFrameworks`, `usr/lib`, and each platform's `Info.plist`.
- `XcodeDefault.xctoolchain`: `usr/lib/swift`, `usr/lib/swift_static`, `usr/lib/clang`, `usr/include` and its `Info.plist`.
- Swift back-deployment libraries for device and simulator: `usr/lib/swift-5.5` (`libswift_Concurrency.dylib` for iOS below 15) and `usr/lib/swift-6.2` (`libswiftCompatibilitySpan.dylib` for iOS below 26). About 3 MB. `swift-5.0` is left out because it only serves iOS below 12.2.
- Xcode's `version.plist`, the source of the `DTXcode` and `DTXcodeBuild` keys in built `Info.plist` files.

</details>

<details>
<summary>How the archive is read</summary>

An `Xcode.xip` is a XAR container. Its `Content` entry is pbzx-framed, xz-compressed data that decompresses to an odc cpio archive of the real files. `darwin_sdk_kit` streams all three layers in Dart and writes only the entries in the subset above. The progress bar tracks the compressed `Content` stream, the only size the archive declares up front.

cpio stores a hard-linked file's bytes once and leaves later entries of the same `(dev, ino)` group empty. xcross caches the first payload and replays it for the rest of the group, even when that first entry is outside the SDK subset.

</details>

<details>
<summary>The arm64e.x1 stub rewrite (Xcode 27)</summary>

Xcode 27 SDKs list a new `arm64e.x1` slice in every `.tbd` text stub (`targets: [ arm64e-ios, arm64e.x1-ios ]`). Released `ld64.lld` builds do not know that name and reject the whole file with `unknown architecture`. xcross renames the slice to `arm64e` while extracting, and stamps the bundle so an already-installed SDK is scanned only once. Renaming instead of deleting keeps a `targets:` list from ever going empty.

</details>

## Swift pairing

```matrix
Check | Minimum Swift
Host floor (Linux, Windows) | 6.4, for any SDK
Xcode 27 SDK | 6.4, checked from the archive name and again from the extracted SDK
```

The bundle carries Swift module interfaces that only the toolchain it was installed with can compile, so the identity of that toolchain is stamped into the bundle. `xcross flutter doctor` and `xcross compose doctor` compare it with the `swift` now on `PATH`. A version manager switch or distro upgrade is reported with:

```text
The Darwin SDK was installed against Swift "…", but the `swift` now on PATH is "…"
```

Either select the toolchain the SDK was installed with, or reinstall the SDK against the current one.

## CI

The official [CI integrations](ci.md) install the SDK from an Xcode `.xip` URL kept in a secret and derive the cache identity from OS, CPU, Swift, xcross and Xcode. For opaque URLs, set a public `sdk-revision` (`XCROSS_SDK_REVISION`) to enable reuse. Otherwise the driver reinstalls rather than guessing the version. See [CI caching](ci.md) for custom keys and cache visibility.

This repository accepts public Actions cache reads, including by fork PRs. If `.github/actions/setup-darwin-sdk` cannot restore `xcross-darwin.artifactbundle`, seed the cache:

1. Create the `darwin-sdk-seed` GitHub environment and restrict deployments to the protected `main` branch only.
2. In that environment, set `XCODE_XIP_URL` as a secret (direct HTTPS download) and `XCODE_XIP_SHA256` as a variable (the archive's 64-hex SHA-256 digest).
3. Run **Warm Darwin SDK cache** manually from the current `main` tip with write access. The workflow verifies the archive before installation. Only the runner OS and architecture distinguish cache keys. The secret URL stays out of keys and logs.

## Troubleshooting

<details>
<summary>"No Swift toolchain found on PATH, so xcross cannot install the Darwin SDK"</summary>

Install Swift first (swiftly on Linux, `xcross setup` on Windows), open a new shell and check `swift --version`. See [Requirements](requirements.md).

</details>

<details>
<summary>"The Darwin SDK from Xcode 27 requires Swift 6.4 or newer"</summary>

Your `swift` is older than the SDK's interfaces allow. Install a newer Swift from swift.org, then re-run `xcross sdk install`. The check runs before extraction when the file name names the Xcode version, and again on the extracted SDK.

</details>

<details>
<summary>"The Swift toolchain at … ships no sibling clang"</summary>

The SDK is patched with builtin headers from the clang next to `swift`. Reinstall a complete Swift toolchain from swift.org.

</details>

<details>
<summary>"extraction produced no files from the required iOS SDK subset"</summary>

The archive is not a full Xcode (for example Command Line Tools) or is damaged. Download the full `Xcode.xip` again.

</details>

<details>
<summary>"The installed Darwin Swift SDK is incomplete. The previous SDK is preserved at …"</summary>

A previous install was interrupted in a bad state. Move the `.previous` directory back into place, or run `xcross sdk clean` and install again.

</details>

<details>
<summary>"xcrun: no Darwin SDK installed; run `xcross sdk install` first"</summary>

A native-assets hook or SwiftPM build asked the [xcrun shim](native-toolchain.md) for the SDK before one was installed. Run `xcross sdk install`.

</details>

## Related

```cards
cpu | Native toolchain | How clang, `ld64.lld` and Swift are picked. | native-toolchain.md
package | SwiftPM | How packages build against this SDK. | swiftpm.md
wrench | Setup | Install Swift and LLVM first. | setup.md
help | Troubleshooting | More fixes by symptom. | troubleshooting.md
```
