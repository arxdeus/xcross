---
title: Troubleshooting
description: Quick fixes for common xcross setup, device, signing and build problems.
---

First, always:

```sh
xcross flutter doctor   # or: xcross compose doctor
xcross <command> -v  # full tool output
```

## Device

<details>
<summary>No devices connected</summary>

Unlock the iPhone, tap **Trust**, reconnect, rerun `xcross tunnel`. On Windows, install iTunes + iCloud from Apple ([Requirements](requirements.md#windows-apple-drivers)).

</details>

<details>
<summary><code>xcross tunnel</code> fails, or "No RSD tunnel yet"</summary>

Run it from an **Administrator** PowerShell or with `sudo`. Rerun after every reconnect and keep the phone unlocked.

</details>

<details>
<summary>Wi-Fi device won't connect</summary>

Same subnet, UDP 5353 open, phone unlocked. See [Run over Wi-Fi](wireless.md#troubleshooting).

</details>

<details>
<summary>Device runs iOS 16 or older</summary>

Not supported. Launching needs iOS 17+.

</details>

## Toolchain

<details>
<summary><code>swift</code>, <code>clang</code> or <code>ld64.lld</code> missing</summary>

On Linux, install Swift 6.4+ yourself, then `xcross setup`, which installs a working `ld64.lld`. On Windows, `xcross setup` offers Swift and LLVM through winget, Scoop, Chocolatey or `direct`. swiftly's `ld64.lld` shim is rejected on purpose.

</details>

<details>
<summary>Swift too old, or parse errors inside a system module</summary>

Since 2.0, Linux and Windows need a swift.org toolchain 6.4+ (Xcode 27 SDKs use interfaces older compilers reject), and `setup`, `sdk install` and the doctors refuse older ones. Install it (`swiftly install latest`), then rerun `xcross sdk install <Xcode.xip>` so the SDK matches.

</details>

<details>
<summary>SDK errors after changing Swift</summary>

The SDK is tied to one Swift toolchain. Rerun `xcross sdk install <Xcode.xip>`.

</details>

<details>
<summary><code>pymobiledevice3</code> or Python missing</summary>

Windows: install Python 3, then `xcross setup`. Linux: `xcross setup` installs it via `pipx`.

</details>

<details>
<summary>Compose: "Missing JDK 21+"</summary>

Point `JAVA_HOME` at a JDK 21+, or set `roots.javaHome` in [Configuration](configuration.md). Then `xcross compose setup --check`.

</details>

## Signing

<details>
<summary>"Developer Services session has expired"</summary>

Run `xcross auth --apple-id you@example.com` again. Until then, apps that already ran online keep signing from the cache. See [Working offline](authentication.md#working-offline).

</details>

<details>
<summary>Offline run refused (no profile, device not in it, expired)</summary>

Offline signing needs one earlier online run of that app on that device, an unexpired profile (7 days on free accounts) and no new extension, capability or App Group. Reconnect once and run again.

</details>

<details>
<summary>ADI libraries unavailable</summary>

Auto-download covers Windows and Linux on x64 and ARM64. On other architectures, extract the matching Apple Music APK slice yourself and pass `--adi-library-dir`.

</details>

## Build

<details>
<summary>Flutter plugin skipped (CocoaPods only)</summary>

Only SwiftPM plugins build. Use a release with `ios/<package>/Package.swift`.

</details>

<details>
<summary>Windows: "could not build Objective-C module 'UIKit'"</summary>

A Clang module cache race in parallel plugin builds. Fixed in 2.0.2, which prebuilds the SDK modules once and retries a lost race. Run `xcross update`.

</details>

<details>
<summary>Black screen with "Invalid SDK hash" after a Flutter upgrade</summary>

On Linux and Windows `flutter precache --ios` can leave a stale `Flutter.framework`. Since 2.0 xcross checks the engine revision and fetches matching artifacts into its own cache, with a one-time warning. Update xcross if you still see it.

</details>

<details>
<summary>"shader not found" or missing ink sparkle</summary>

Shaders are compiled with the host `impellerc` since 2.0, and `packages/<pkg>/` shader and font paths resolve like `flutter build` since 2.0.1. Run `xcross update`.

</details>

<details>
<summary>Signing fails with "unsupported nested code bundle"</summary>

Resource-only `.bundle` directories (for example `GoogleCastCoreResources.bundle` or SwiftPM resource bundles) are sealed as resources since 2.0.2. Run `xcross update`.

</details>

<details>
<summary>Release / AOT build rejected</summary>

Flutter release needs `gen_snapshot`, which only runs on macOS. xcross does debug (JIT) only.

</details>

<details>
<summary>Compose rebuilds are slow</summary>

The first Kotlin/Native build is slow (a whole-program compile). Later unchanged builds skip `konanc`. Use `xcross compose run --watch`.

</details>

<details>
<summary>Stale build output</summary>

`xcross flutter clean` or `xcross compose clean` clears this project's xcross caches. `xcross sdk clean` removes the Darwin SDK.

</details>

Still stuck? [Open an issue](https://github.com/arxdeus/xcross/issues) with the `-v` log, host OS and iOS version.
