---
title: Introduction
description: Build, sign and run Flutter, DartNative, Compose Multiplatform and Swift apps on an iPhone with xcross.
---

xcross builds, signs, installs, launches and debugs **Flutter**, **[DartNative](dartnative.md)**, **Compose Multiplatform**, and **Swift / Xcode** iOS apps on a real iPhone, straight from Windows or Linux (and macOS, if you have one). No Xcode, no VM, no WSL.

```flow
cpu | Windows / Linux | your machine
code | Flutter, DartNative, CMP or Swift | your project
zap | xcross | build · sign · launch
smartphone | iPhone | iOS 17+
```

It is not a wrapper around `flutter build ios` or `xcodebuild`. It reimplements the iOS build, signing and CoreDevice launch pipeline in pure Dart on top of the official Swift and LLVM compilers. See [How it works](how-it-works.md).

## What you get

For **DartNative**, [build a device app or IPA](dartnative-build.md), [run with hot reload](dartnative-run.md) or [install a standalone app](dartnative-install.md). The table below compares the other three project types.

```matrix
Feature | Flutter | Compose | Swift / Xcode
Build `.app` / `.ipa` for devices | yes: debug (JIT), profile and release (AOT), from every host | yes | yes: debug and release, `.xcodeproj`/`.xcworkspace` and SwiftPM
Install + launch on device | yes | yes | yes
Reload loop | yes: hot reload `r` / `R` | partial: fast restart `--watch` | partial: fast restart `--watch`
Breakpoints + DevTools | yes: VS Code, JetBrains | partial: native attach, no Kotlin DAP yet | partial: native attach
Simulator builds | yes: debug, as with Flutter on a Mac | yes: any supported host (build-only off macOS) | yes: any host (build-only)
USB and Wi-Fi | yes | yes | yes
Free Apple ID signing | yes | yes | yes
Offline runs after the first | yes | yes | yes
Windows / Linux ARM64 hosts | yes | no | yes
```

## Start here

```steps
Check your host | | [Requirements](requirements.md) lists Flutter, Swift 6.4+, LLVM, Python and `Xcode.xip`.
Install xcross | | One line for [Windows, Linux or macOS](installation.md), or the [Nix flake](nixos.md).
Install toolchains | xcross setup | Shows the setup script's source and SHA-256, then asks before running it.
Build the Darwin SDK once | xcross sdk install ~/Downloads/Xcode.xip | You are solely responsible for complying with [Apple’s SDK license](darwin-sdk.md#install), which prohibits SDK use on non-Apple-branded hardware.
Sign in | xcross auth --apple-id you@example.com | Free accounts work. See [Authentication](authentication.md).
Run | xcross flutter run | Or use `xcross dn run`, `xcross compose run` or `xcross swift run`. See [Quick start](quick-start.md).
```

## Pick your path

```cards
flutter | Flutter | Hot reload, breakpoints and DevTools on device. | quick-start.md
code | DartNative | Set up the SDK, build an IPA and hot reload on iPhone. | dartnative.md
kotlin | Compose Multiplatform | Kotlin/Native builds with a fast restart loop. | compose.md
code | Swift & Xcode | Native `.xcodeproj`/`.xcworkspace` and SwiftPM apps. | swift.md
download | Install | One-line installer for Windows, Linux or macOS. | installation.md
help | FAQ | Limits, CI, accounts, plugins. | faq.md
```

## Flutter

```cards
play | flutter run | Build, sign, install and attach with hot reload. | flutter-run.md
package | flutter build | `.app` and `.ipa` in debug, profile or release. | flutter-build.md
zap | Hot reload | DevFS reimplemented: `r`, `R`, expression evaluation. | hot-reload.md
layers | Plugins | SwiftPM iOS plugins compiled on any host. | flutter-plugins.md
check | flutter doctor | Every toolchain and SDK check in one report. | flutter-doctor.md
```

## Compose Multiplatform

```cards
kotlin | Compose overview | What works, what doesn't, and the loop. | compose.md
archive | Project layout | How xcross reads `iosApp`, Gradle and Xcode projects. | compose-project.md
play | compose run | Build, install, relaunch with `--watch`. | compose-run.md
code | SwiftUI hosts | A `@main` SwiftUI app with Swift packages. | compose-swiftui.md
cpu | Kotlin/Native | `konanc` toolchain, caching and fingerprints. | kotlin-native.md
```

## Swift and Xcode

```cards
code | Swift overview | Native `.xcodeproj`/`.xcworkspace` and SwiftPM (`Package.swift` + `xcross_project.yaml`) apps. | swift.md
archive | Native Xcode projects | Multi-target graphs, `.xcscheme`, `.xcconfig`, ObjC bridging. | swift.md#native-xcode-projects
package | SwiftPM apps | `xcross swift new`, `.library` and `.executable` products, `swift:` settings. | swift.md#swiftpm-apps
play | Build, run and watch | `--watch` content-hash rebuilds and simulator builds on any host. | swift.md#watch-mode
```

## Signing and app bundle

```cards
key | Authentication | Apple ID or App Store Connect API key. | authentication.md
lock | Code signing | In-process Mach-O signing, no `codesign`. | code-signing.md
settings | Bundle identity | Bundle ids, versions and App IDs. | bundle-identity.md
shield | Entitlements | Capabilities read from `CODE_SIGN_ENTITLEMENTS`. | entitlements.md
archive | App resources | `Assets.car`, launch screens and icons. | app-resources.md
layers | App extensions | Widgets and other extension targets. | app-extensions.md
```

## Devices and debugging

```cards
smartphone | Devices | Discovery, pairing and Developer Mode. | devices.md
usb | Tunnel | The iOS 17+ RSD tunnel and `xcross tunnel`. | tunnel.md
wifi | Wi-Fi | Pair once over USB, then go wireless. | wireless.md
eye | Debugging | Breakpoints, DevTools and native attach. | debugging.md
code | IDE integration | VS Code and JetBrains in one command. | ide-integration.md
```

## Toolchain

```cards
archive | Darwin SDK | Built once from `Xcode.xip`. | darwin-sdk.md
wrench | Setup | Script-driven toolchain install. | setup.md
package | SwiftPM | The shared Swift package engine. | swiftpm.md
cpu | Native toolchain | `clang`, `ld64.lld` and the bundled `xcrun`. | native-toolchain.md
code | Swift macros | SwiftUI and `#Preview` macros off macOS. | swift-macros.md
```

## Operations and reference

```cards
download | Caching | Engine artifacts, AOT compilers and pruning. | caching.md
refresh | Updates | `xcross update` and release verification. | updates.md
settings | Configuration | `config.yaml`, project files and recipes. | configuration.md
code | CLI reference | Every command and flag. | cli.md
key | Environment variables | Every `XCROSS_*` variable. | environment-variables.md
zap | Shell completion | Tab completion for bash, zsh and more. | shell-completion.md
alert | Troubleshooting | Fixes by symptom. | troubleshooting.md
```

## Under the hood

```cards
layers | Architecture | Packages, layering and the build pipelines. | architecture.md
package | Packages | The seven Dart packages and how they compose. | packages.md
shield | Security | Credentials, verification and network endpoints. | security.md
```

## Limits

> [!IMPORTANT]
> Flutter debug (JIT), profile and release (AOT) builds for devices work on Linux, Windows and macOS. Launching needs **iOS 17+** on the device. The Simulator target builds in debug only, a Flutter limitation: Flutter ships JIT-only simulator engines and its own `flutter build ios --simulator --release` refuses too. See [Build modes and targets](flutter-build.md#build-modes-and-targets).

> [!NOTE]
> On Linux and Windows, Flutter AOT uses a `gen_snapshot` from [xcross_gen_snapshot](https://github.com/arxdeus/xcross_gen_snapshot) releases, checked against the engine revision and two SHA-256 digests before use. On macOS xcross uses Flutter's own.

> [!WARNING]
> Flutter iOS builds on Windows and Linux accept [a subset of plugin podspecs](flutter-plugins.md#cocoapods-only-plugins). Flutter, Compose SwiftUI and Xcode hosts can also use a [project Podfile](requirements.md#cocoapods). Xcode-only compilers (`.metal`, `.xcdatamodeld`, `.mlmodel`) and custom shell script phases are skipped with a warning; see [Limits and workarounds](swift.md#limits-and-workarounds).

## License and credits

xcross is [AGPL-3.0](../LICENSE) licensed (since 2.0) and lives at [github.com/arxdeus/xcross](https://github.com/arxdeus/xcross). It builds on ideas from [xtool](https://github.com/xtool-org/xtool), [Provision](https://github.com/Dadoum/Provision) and [anisette-v3-server](https://github.com/Dadoum/anisette-v3-server).
