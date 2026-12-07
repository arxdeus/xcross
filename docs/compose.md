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

## Get started

```steps
Host setup (once) | xcross setup
Kotlin/Native toolchain (once) | xcross compose setup | Add `--check` to verify without installing, `--force` to refresh the cache.
Build | xcross compose build | From your Gradle project root. `--ipa` packages an `.ipa`.
Run on the device | xcross compose run --watch | Needs `xcross tunnel` running. See [Quick start](quick-start.md).
```

## What gets built

```matrix
Project entry | Output | `compose run`
Kotlin `ComposeUIViewController` | `.app` | yes
SwiftUI `@main` host | `.app` | yes
Framework-only KMP module | `.framework` | no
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

## Hosts

```matrix
Host | Compose builds
Windows x64 | yes
Linux x64 | yes
Windows ARM64 | no: Kotlin/Native ships x64 Windows compilers only
Linux arm64 | no: blocked by upstream Kotlin/Native artifacts
```

Check your machine and project with `xcross compose doctor`. It lists every Compose requirement on its own row, and treats a missing Kotlin/Native download as a warning since the first build fetches it.

> [!NOTE]
> Compose apps run natively attached for supervision and logs. There is no Kotlin source-level DAP yet, so IDE breakpoints are Flutter-only for now.

## Flags

| Command | Useful flags |
|---|---|
| `compose build` | `--configuration debug\|release`, `--bundle-id`, `--app-name`, `--ipa`, `-v` |
| `compose run` | `-d` / `-u` device, `--usb`, `--wifi`, `--bundle-id`, `-a` app args, `--watch`, `-v` |
| `compose setup` | `--check`, `--force`, `-v` |
| `compose doctor` | read-only readiness check |
| `compose clean` | clear this project's xcross build output and Kotlin/Native caches |

The App ID choice (original or `XCR-` prefixed) made on the first device run is saved in `xcross_project.yaml`. See [App ID on first device run](cli.md#app-id-on-first-device-run).

Full list: [CLI reference](cli.md#compose).

> [!TIP]
> Custom JDK or Kotlin/Native cache location? Set `roots.javaHome` and `roots.konanData` in [Configuration](configuration.md#recipes).
