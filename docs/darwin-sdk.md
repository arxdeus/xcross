---
title: Darwin SDK
description: Turn an Xcode.xip into a private iOS SDK, once, without installing Xcode or macOS.
---

iOS headers and frameworks only ship inside Xcode. xcross reads them straight out of the archive, once.

```flow
archive | Xcode.xip | from xcodereleases.com
package | xar → pbzx → cpio | pure-Dart readers
layers | Darwin SDK bundle | sysroot + frameworks
cpu | Swift + LLVM | build for iOS
```

## Install

```powershell tab="Windows"
xcross sdk install C:\Downloads\Xcode.xip
```

```sh tab="Linux"
xcross sdk install ~/Downloads/Xcode.xip
```

Runs once per Xcode archive and is shared by Flutter and Compose builds. Re-running replaces the old SDK. On macOS you can point it at an installed `Xcode.app` instead of a `.xip`.

```sh
xcross sdk clean   # remove the SDK and any leftover backup or staging copies
```

> [!IMPORTANT]
> The SDK is patched for your **current Swift toolchain**. Change Swift, re-run `sdk install`. Xcode 27 SDKs need Swift **6.4+** on Linux and Windows, and `sdk install` checks this before the long extraction.

## Where it lives

| Host | Path |
|---|---|
| Windows | `%APPDATA%\xcross\swift-sdks\xcross-darwin.artifactbundle` |
| Linux | `~/.config/xcross/swift-sdks/xcross-darwin.artifactbundle` |

> [!WARNING]
> Use a full `Xcode.xip`, not Command Line Tools. Never redistribute the extracted SDK.
