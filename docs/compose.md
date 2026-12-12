---
title: Compose Multiplatform
description: Build, install, run and debug Compose Multiplatform (KMP) iOS apps from Windows or Linux with xcross compose.
label: Compose Multiplatform
---

`xcross compose` builds Kotlin Multiplatform iOS apps with the same SDK, compilers and signing as Flutter. No Mac, no Xcode.

```flow
kotlin | Kotlin sources | Gradle → klib
layers | Framework | `konanc` (cached)
cpu | Runner | ObjC or SwiftUI host
lock | Sign + install | your Apple ID
smartphone | Launch | attached via CoreDevice
```

```cards
settings | Project detection | How xcross finds the KMP module, the entry point and the iOS app folder. | compose-project.md
play | Build and run | `compose build`, `run --watch`, `clean`, `doctor` and the fast restart loop. | compose-run.md
code | SwiftUI host | Swift sources, import checks and Swift packages of an `@main` app. | compose-swiftui.md
cpu | Kotlin/Native | Toolchain download, compiler caches, patches and the JDK. | kotlin-native.md
```

## Get started

```steps
Host setup (once) | xcross setup
Darwin SDK (once) | xcross sdk install /path/to/Xcode.xip | See [Darwin SDK](darwin-sdk.md).
Kotlin/Native toolchain (once) | xcross compose setup | Add `--check` to verify without installing, `--force` to refresh the cache.
Check the project | xcross compose doctor | Run from your Gradle project root.
Build | xcross compose build | `--ipa` packages an `.ipa`, `--sign` signs it for one device.
Run on the device | xcross compose run --watch | Needs `xcross tunnel` running. See [Quick start](quick-start.md).
```

> [!NOTE]
> Physical-device launch requires iOS 17 or later. The app itself targets iOS 15.0 and up.

## What gets built

```matrix
Project entry | Output | `compose run`
Kotlin `ComposeUIViewController` | `.app` | yes
SwiftUI `@main` host | `.app` | yes
Framework-only KMP module | `.framework` | no
```

With both a Kotlin entry and a SwiftUI host, the default `--entry auto` builds the SwiftUI host, as Xcode would. `--entry kotlin` generates an Objective-C runner around the Kotlin entry instead. `--framework` builds only the Kotlin/Native framework. Details in [Project detection](compose-project.md).

```text
build/xcross-ios/                # device builds (framework, .app, konanc args, caches)
build/xcross-ios-simulator/      # --target-platform simulator
build/xcross-compose/            # Swift runner, generated runner sources, module cache
```

## The restart loop

Kotlin/Native compiles ahead of time, so there is no in-place hot reload. `--watch` gives you the next best thing:

```keys
r | Rebuild if `.kt` / `.kts` / `.toml` / `.properties` changed, then reinstall + relaunch
q | Quit
```

An unchanged `r` leaves the app alone. Unchanged inputs skip `konanc` entirely:

```flow
refresh | Full rebuild | ~145 s
zap | Cached rebuild | ~12 s
```

The full story, including what else is watched, is in [Build and run](compose-run.md).

## Hosts

```matrix
Host | Compose builds
Windows x64 | yes, plus `--target-platform simulator` builds
Linux x64 | yes, plus `--target-platform simulator` builds
macOS arm64 / x64 | yes, plus `--target-platform simulator` builds
Windows ARM64 | no: Kotlin/Native ships x64 Windows compilers only
Linux arm64 | no: blocked by upstream Kotlin/Native artifacts
```

Check your machine and project with `xcross compose doctor`. It lists every Compose requirement on its own row, and treats a missing Kotlin/Native download as a warning since the first build fetches it. See [Kotlin/Native](kotlin-native.md) for why the ARM64 hosts are blocked.

> [!NOTE]
> Compose apps run natively attached for supervision and logs. There is no Kotlin source-level DAP yet, so IDE breakpoints are Flutter-only for now.

## Flags

| Command          | Useful flags                                                                                                                                           |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `compose build`  | `--configuration debug\|release`, `--bundle-id`, `--app-name`, `--ipa`, `--framework`, `--sign`, `--entry`, `--ios-app-dir`, `--target-platform`, `-v` |
| `compose run`    | `-d` / `-u` device, `--usb`, `--wifi`, `--device-connection`, `--bundle-id`, `-a` app args, `--entry`, `--ios-app-dir`, `--watch`, `-v`                |
| `compose setup`  | `--check`, `--force`, `-v`                                                                                                                             |
| `compose doctor` | read-only readiness check                                                                                                                              |
| `compose clean`  | clear this project's xcross build output and Kotlin/Native caches                                                                                      |

The App ID choice (original or `XCR-` prefixed) made on the first device run is saved in `xcross_project.yaml`. See [App ID on first device run](cli.md#app-id-on-first-device-run).

Full list: [CLI reference](cli.md#compose). Every flag with its default: [Build and run](compose-run.md).

> [!TIP]
> Custom JDK or Kotlin/Native cache location? Set `roots.javaHome` and `roots.konanData` in [Configuration](configuration.md#recipes).

## Limits

```cards
alert | No CocoaPods | A SwiftUI host can use Swift packages from its Xcode project, not pods. | compose-swiftui.md
alert | No hot reload | Kotlin/Native always compiles ahead of time, in both `debug` and `release`. You get a fast restart instead. | compose-run.md
alert | No Kotlin DAP | Launches are supervised for logs, without source breakpoints.
alert | No ARM64 Linux or Windows | Kotlin/Native publishes no Linux or Windows ARM64 compiler host. | kotlin-native.md
alert | Simulator is build-only off macOS | `--target-platform simulator` builds `.app` bundles on Windows, Linux and macOS; running them in the iOS Simulator needs macOS. | compose-run.md
```

Xcode script phases, such as Gradle's `embedAndSignAppleFrameworkForXcode`, are not run. xcross builds and links the KMP framework itself.

## Related

```cards
settings | Project detection | Modules, entry points, iOS app folder, `xcross_project.yaml`. | compose-project.md
play | Build and run | Commands, flags, watch loop, troubleshooting. | compose-run.md
code | SwiftUI host | Swift sources, imports and SwiftPM. | compose-swiftui.md
cpu | Kotlin/Native | Toolchain, caches, JDK, host matrix. | kotlin-native.md
key | Bundle identity | Original or `XCR-` prefixed App IDs. | bundle-identity.md
smartphone | Devices | Picking a device for `compose run`. | devices.md
```
