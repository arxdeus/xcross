---
title: Host and target architectures
description: Choose the xcross download for your computer and the right iOS build target for a physical iPhone or Simulator.
---

Choose your **xcross download** for the computer that runs the command. Choose your **build target** for the device that will run the app. You can build an iPhone app on an x64 computer.

## Choose a host

The [installer](installation.md) detects your operating system and CPU. For a manual installation, match the release archive to your computer:

| Computer | Release archive |
| --- | --- |
| Windows on Intel or AMD | `xcross-windows-x64.zip` |
| Windows on Arm | `xcross-windows-arm64.zip` |
| Linux `x86_64` | `xcross-linux-x64.tar.gz` |
| Linux `aarch64` | `xcross-linux-arm64.tar.gz` |

On Linux, use `uname -m` to check your CPU. On Windows, check **Settings → System → About → System type**. The Windows installer selects Arm64 on an Arm PC even if you start it from an emulated x64 PowerShell.

On macOS, use `./install.sh --local` from a source checkout. See [Installation](installation.md).

Your framework's tools must also support your computer. For example, [Compose Multiplatform](compose.md) requires an x64 host on Linux and Windows. For [DartNative](dartnative-doctor.md), check the SDK's iOS files and compiler before building in release mode.

## Choose an iOS target

| Destination | Build option | What you can do |
| --- | --- | --- |
| Physical iPhone | `--target-platform iphone` (default) | Sign and install the app, or package it as an IPA. |
| Apple Silicon iOS Simulator | `--target-platform simulator` | Build an `.app` and open it in a compatible Simulator on macOS. |

Both destinations can use ARM64, but their bundles are **not interchangeable**. If a device rejects a simulator build, rebuild for `iphone` instead of re-signing the simulator bundle.

```sh tab="Flutter"
xcross flutter build --target-platform iphone
```

```sh tab="DartNative"
xcross dn build --target-platform iphone
```

```sh tab="Compose"
xcross compose build --target-platform iphone
```

```sh tab="Swift"
xcross swift build --target-platform iphone
```

For Flutter and DartNative, simulator builds are debug only. For a device launch with `run`, use a [physical iPhone with iOS 17 or later](devices.md).

## Check a bundle

Run `xcross inspect` on the `.app` or `.ipa` to see its binaries and signing information. Replace the example path with the path printed by your build.

```sh
xcross inspect ./MyApp.app
```

If the linker reports a platform mismatch, check that each [binary dependency](swiftpm.md#binary-targets-and-xcframeworks) includes a slice for the selected destination.
