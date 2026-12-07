---
title: How it works
description: Follow your project from source to a running app on an iPhone, and see why none of it needs a Mac.
---

xcross does not wrap Apple's tools. It reimplements the iOS build, signing and launch pipeline in pure Dart, on top of the official Swift and LLVM compilers and the same engine artifacts and device protocols the official tooling uses.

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
code | Kernel compile | `frontend_server` → `app.dill` (JIT) or AOT kernel
cpu | AOT snapshot | `gen_snapshot` → `App.framework/App` (profile, release on devices, every host)
package | SwiftPM plugins | built into one `libFlutterPluginsGenerated.dylib`
zap | Hot reload | DevFS upload + `reloadSources` over the VM Service
```

```flow vertical tab="Compose"
kotlin | Kotlin sources | Gradle compiles the klib
layers | Kotlin/Native | `konanc` links the iOS framework (fingerprinted)
cpu | Runner | generated ObjC host or your SwiftUI `@main`
refresh | Watch loop | `r` rebuilds, reinstalls and relaunches
```

## One run, step by step

What `xcross flutter run` does on a Linux or Windows host:

```steps
Load config and host | | `createNativeXcrossContext()` detects the OS and builds a host context. Config, toolchains and the Darwin SDK are resolved.
Fetch engine artifacts | | `IosEngineCache` downloads what `flutter` would cache for your SDK's engine hash, once.
Compile Dart | | `frontend_server` writes `app.dill`, laid out as `App.framework` the way Flutter does.
Build native code | | SwiftPM plugins, native-asset hooks and the `Runner` shim compile with `swift`, `clang` and `ld64.lld` against the Darwin SDK.
Assemble the bundle | | `Flutter.framework`, `Info.plist`, `Assets.car`, `flutter_assets` and entitlements go into `.app`.
Provision and sign | | `apple_developer_kit` gets a certificate and profile, then signs every Mach-O in-process.
Install and launch | xcross tunnel | `pymobiledevice3` installs. `CoreDeviceLauncher` launches suspended and attaches gdb-remote.
Attach the VM Service | | The Dart VM Service is port-forwarded to localhost. Hot reload and DevTools connect there.
```

## Why no Mac is needed

```cards
archive | Darwin SDK | Extracted once from `Xcode.xip` by pure-Dart xar, pbzx and cpio readers. | darwin-sdk.md
cpu | Upstream compilers | Swift and LLVM target `arm64-apple-ios` from any host. | native-toolchain.md
key | Native signing | GrandSlam, Developer Services and Mach-O signing, spoken directly. | code-signing.md
smartphone | Open device protocols | `pymobiledevice3` and a Dart gdb-remote client, over USB or Wi-Fi. | tunnel.md
code | Bundled `xcrun` | Answers the `xcrun` calls Flutter and SwiftPM make, from the Darwin SDK. | native-toolchain.md
zap | Prebuilt AOT compiler | `gen_snapshot` from xcross_gen_snapshot on Linux and Windows. | flutter-build.md
```

## What each piece replaces

```matrix
Apple / Flutter tool | xcross replacement | Where
`xcodebuild` | direct `clang` + `ld64.lld` + `swift build` | `xcross`
Xcode SDK install | `xcross sdk install` from `Xcode.xip` | `darwin_sdk_kit`
`actool`, `ibtool` | pure-Dart `Assets.car` and storyboard compilers | `xcross`
`codesign`, Xcode account | GrandSlam + Developer Services + in-process signer | `apple_developer_kit`
`devicectl`, `debugserver` launch | RSD tunnel + CoreDevice + gdb-remote | `dart_mobile_device`
Flutter tool's resident runner | persistent `frontend_server` + DevFS | `frontend_server_kit`
`xcrun` | bundled `xcrun` executable | `xcross`
```

## Offline after the first run

Everything a run needs is cached locally: engine artifacts per engine revision, the Darwin SDK, the Kotlin/Native toolchain, SwiftPM checkouts, and the signing certificate and provisioning profiles under `<config dir>/signing`. A later run without network signs with the cached profile. See [Working offline](authentication.md#working-offline) and [Caching](caching.md).

## What still needs macOS

> [!NOTE]
> Nothing at build time. Flutter publishes its iOS AOT `gen_snapshot` for macOS only, so on Linux and Windows xcross downloads one built by [xcross_gen_snapshot](https://github.com/arxdeus/xcross_gen_snapshot) for your Flutter release. Each published compiler produced output byte-identical to Flutter's own on the reference app, and xcross checks the engine revision and both digests before using it.

> [!IMPORTANT]
> Launching needs iOS 17 or later, because xcross speaks CoreDevice over the RSD tunnel, not the pre-17 debug path.

<details>
<summary>Is the engine rebuilt or patched?</summary>

No. `IosEngineCache` reads the engine revision from your Flutter SDK and downloads the same `Flutter.xcframework`, JIT snapshots, `frontend_server` and patched Dart SDK that `flutter precache` would. On Linux and Windows, SDK iOS artifacts are reused only when the `FlutterEngine` revision matches, so a stale cache can't ship an "Invalid SDK hash" black screen.

</details>

<details>
<summary>Is the build reproducible across hosts?</summary>

CI builds the same Flutter example on Linux, Windows and macOS and compares AOT output with a digest verifier (`ios_native_parity.py`, `aot_run_smoke.py`). See [Architecture](architecture.md#what-ci-verifies).

</details>

## Related

```cards
layers | Architecture | The pipelines, packages and layering in depth. | architecture.md
package | Packages | Each Dart package and its public API. | packages.md
shield | Security | Credentials, verification and network endpoints. | security.md
play | Quick start | From zero to a running app. | quick-start.md
```
