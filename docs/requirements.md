---
title: Requirements
description: What your Windows or Linux host, your iPhone and your project need before running Flutter or Compose Multiplatform apps with xcross.
---

## Host

```matrix
Tool | Flutter | Compose | Get it
Swift **6.4+** | yes | yes | [swift.org](https://www.swift.org/install/)
LLVM + `ld64.lld` | yes | yes | [releases.llvm.org](https://releases.llvm.org/)
Python 3 + `pymobiledevice3` | yes | yes | via `xcross setup`
`Xcode.xip` (once) | yes | yes | [xcodereleases.com](https://xcodereleases.com/)
Flutter SDK | yes | no | [flutter.dev](https://flutter.dev)
JDK 21+ | no | yes | any vendor
Kotlin/Native | no | yes | via `compose setup`
```

> [!IMPORTANT]
> Install **Swift 6.4 or newer** first (on macOS, the Swift paired with your Xcode). `setup`, `sdk install` and the doctors reject older swift.org toolchains. `xcross sdk install` patches the SDK for the active Swift toolchain, so switching Swift later means re-running it.

## Per host

```sh tab="Windows"
# Runs the winget, Scoop or Chocolatey setup script (asks which if several),
# or direct.ps1 when none is installed. Each package is confirmed first:
# VS Build Tools, Swift, LLVM, Python, then pymobiledevice3.
xcross setup
xcross setup --manager winget   # pick one explicitly
```

```sh tab="Linux"
# Install Swift from swift.org (swiftly is easiest), then:
xcross setup   # apt / dnf / pacman: clang, lld, usbmuxd, pipx, pymobiledevice3
```

```sh tab="WSL"
# On Windows: attach the iPhone to WSL
usbipd attach --wsl --busid <BUSID>
# Inside WSL: same as Linux
xcross setup
```

### Windows: Apple drivers

USB access needs Apple's drivers. Install both from Apple, **not** the Microsoft Store:

```cards
download | iTunes | Apple Mobile Device driver + service. | https://www.apple.com/itunes/download/win64
download | iCloud | Apple Application Support for sign-in and pairing. | https://updates.cdn-apple.com/2020/windows/001-39935-20200911-1A70AA56-F448-11EA-8CC0-99D41950005E/iCloudSetup.exe
```

No need to sign in to either. Reconnect the iPhone and tap **Trust This Computer**.

## Device

```cards
smartphone | Physical iPhone | No Simulator support.
check | iOS 17 or later | Required for the CoreDevice launch path.
usb | USB or Wi-Fi | Wi-Fi after a one-time pairing. See [wireless](wireless.md).
```

## Host architectures

```matrix
Release | Flutter | Compose
Windows x64 | yes | yes
Windows ARM64 | yes | no
Linux x86_64 | yes | yes
Linux aarch64 | yes | no
```

Compose's Kotlin/Native compiler only ships for x64 hosts on Windows and Linux. The Windows installer picks the native ARM64 build even from an emulated x64 PowerShell.

Check it all at once with `xcross flutter doctor` or `xcross compose doctor`.
