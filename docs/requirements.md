---
title: Requirements
description: What your Windows or Linux host, your iPhone and your project need before running Flutter or Compose Multiplatform apps with xcross.
---

## Host

> [!WARNING]
> **You are solely responsible for complying with [Apple’s SDK license](https://www.apple.com/legal/sla/docs/xcode.pdf).** It prohibits installing or using the iOS SDK on non-Apple-branded hardware.

```matrix
Tool | Flutter | Compose | Get it
Swift **6.4+** | yes | yes | [swift.org](https://www.swift.org/install/)
clang **20+** (LLVM) | yes | yes | via `xcross setup`
`ld64.lld` **19+** (LLVM lld) | yes | yes | via `xcross setup`
Python 3 + `pymobiledevice3` | yes | yes | via `xcross setup`
`Xcode.xip` (once) | yes | yes | [xcodereleases.com](https://xcodereleases.com/)
Flutter SDK | yes | no | [flutter.dev](https://flutter.dev)
JDK 21+ | no | yes | any vendor
Kotlin/Native | no | yes | via `compose setup`
```

> [!IMPORTANT]
> Install **Swift 6.4 or newer** first (on macOS, the Swift paired with your Xcode). `setup`, `sdk install` and the doctors reject older swift.org toolchains. `xcross sdk install` patches the SDK for the active Swift toolchain, so switching Swift later means re-running it.

Details on how each tool is found and probed: [Native toolchain](native-toolchain.md). The SDK side: [Darwin SDK](darwin-sdk.md).

```cards
cpu | Stock LLVM, not Swift's | The Swift toolchain's own `ld64.lld` cannot link Mach-O for iOS on Windows. xcross probes every linker and prefers stock LLVM.
alert | lld 18 and older | Miswire Objective-C selector stubs. xcross repairs the output and warns. lld 19+ is clean.
code | clang vs. libc++ | The Xcode 26 libc++ headers need a recent clang (`__builtin_clzg`). `xcross setup` installs clang 20+.
```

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

```sh tab="macOS"
# Swift comes with Xcode or Command Line Tools (or swiftly). Then:
xcross setup   # Homebrew: llvm, lld, pipx, pymobiledevice3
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
smartphone | Physical iPhone | Required to run apps. Simulator `.app` builds are build-only, Flutter in debug. See [flutter build](flutter-build.md#build-modes-and-targets).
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

## Disk and network

- `xcross sdk install` reads a full `Xcode.xip` (many gigabytes) and needs room for the extracted iOS subset next to any existing SDK, because the new one is staged before the old one is removed.
- The first `xcross setup` fetches its manifest from GitHub. SwiftPM plugin builds fetch package dependencies from their git hosts.

## CocoaPods

Ruby and CocoaPods are optional unless the app has a `Podfile`. xcross checks these locations:

| Build | Podfile location |
| --- | --- |
| Swift Xcode project or workspace | `Podfile` at the project root |
| Compose SwiftUI host | `Podfile` in the iOS app directory, usually `iosApp/Podfile` |
| Flutter iOS | `ios/Podfile`, including projects using Flutter's `podhelper` |

Install Ruby yourself. `xcross setup` does not download Ruby, and missing CocoaPods tools produce doctor warnings rather than blocking unrelated builds. Tested with Ruby 3.3 and CocoaPods 1.16.2.

- **Standalone:** Run `gem install cocoapods` and make sure `pod` is on `PATH`.
- **Bundler:** If `BUNDLE_GEMFILE` is set or a `Gemfile` exists beside the Podfile or one directory above it, include `cocoapods` in that bundle. Put `bundle` on `PATH` and run `bundle install` in the Gemfile directory.
- **Windows:** Ruby's `ffi` needs `libcurl.dll` on `PATH` matching the Ruby process architecture. For RubyInstaller x64, put the directory containing the DLL from the curl.se Windows x64 distribution on `PATH`. Give the build account permission to create symbolic links. xcross sets `COCOAPODS_SKIP_CACHE=1` for the Windows installer because CocoaPods 1.16 tries to delete an open cache lock file. The project still keeps `Pods/` and `Podfile.lock`.

> **Build only trusted projects and dependencies.** In the Podfile directory, xcross runs `pod install` (or `bundle exec pod install` with Bundler). CocoaPods executes Ruby, including installation hooks, with your account's permissions. It can download dependencies, modify project files and create or update `Podfile.lock`.

xcross then compiles native targets from the generated `Pods/Pods.xcodeproj` and links them statically. Installation hooks are distinct from Xcode build phases. A successful install does not mean that custom Xcode build scripts or dynamic framework embedding will work.

## Check it

```sh
xcross flutter doctor    # Flutter projects
xcross compose doctor    # Compose Multiplatform projects
```

Both check Swift (and that it matches the installed SDK), clang, `ld64.lld` and the Darwin SDK. Fix anything red with [`xcross setup`](setup.md), then re-run.

## Related

```cards
download | Installation | Get the `xcross` binary. | installation.md
wrench | Setup | Install the core toolchain in one confirmed run. | setup.md
archive | Darwin SDK | Turn `Xcode.xip` into the iOS SDK. | darwin-sdk.md
layers | NixOS | All requirements from the flake. | nixos.md
```
