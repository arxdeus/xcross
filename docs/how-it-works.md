---
title: How it works
description: What happens when you run xcross flutter run or xcross compose run, from source to a running app on an iPhone.
---

xcross does not wrap Apple's tools. It reimplements the iOS build, signing and launch pipeline in pure Dart, on top of the official Swift and LLVM compilers.

## Shared pipeline

Both frameworks end in the same place: a signed `.app` launched over the iOS 17+ CoreDevice tunnel.

```flow
code | Compile | framework-specific
cpu | Link Runner | `clang` + `ld64.lld`
lock | Sign | in-process, no `codesign`
download | Install | `pymobiledevice3`
play | Launch | CoreDevice RSD tunnel
```

## Per framework

```flow vertical tab="Flutter"
flutter | Engine artifacts | the exact engine your Flutter SDK pins
code | Kernel compile | `frontend_server` → `app.dill` (JIT)
package | SwiftPM plugins | built into one `libFlutterPluginsGenerated.dylib`
zap | Hot reload | DevFS upload + `reloadSources` over the VM Service
```

```flow vertical tab="Compose"
kotlin | Kotlin sources | Gradle compiles the klib
layers | Kotlin/Native | `konanc` links the iOS framework (cached)
cpu | Runner | ObjC or SwiftUI host app
refresh | Watch loop | `r` rebuilds, reinstalls and relaunches
```

## Why no Mac is needed

```cards
archive | Darwin SDK | Extracted once from `Xcode.xip` by pure-Dart readers.
cpu | Upstream compilers | Swift + LLVM target iOS from any host.
key | Native signing | Apple Developer Services, spoken directly.
smartphone | Open device protocols | `pymobiledevice3` over USB or Wi-Fi.
```

The only thing that truly needs macOS is Flutter's AOT `gen_snapshot`, which is why Flutter runs are debug (JIT) only.

Deep dive: [Architecture](architecture.md).
