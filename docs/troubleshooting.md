---
title: Troubleshooting
description: Quick fixes for common xcross setup, device, signing and build problems.
---

Most problems show up in a doctor run, and the rest in a verbose log. Start here, then find your symptom below.

```steps
Run the doctor | xcross flutter doctor | Or `xcross compose doctor`. Read-only, groups project, toolchain and deployment.
Rerun with full output | xcross flutter run -v | `-v` works on every command and shows each tool line.
Check the config | xcross config validate | Catches bad paths and a `PATH` that shadows `clang` or `ld64.lld`.
Update | xcross update | Many symptoms below are fixed in a newer release.
```

```cards
smartphone | Device | Tunnel, pairing, Wi-Fi. | #device
wrench | Toolchain | Swift, LLVM, SDK, Python, JDK. | #toolchain
key | Signing | Sessions, anisette, offline. | #signing
package | Build | Plugins, shaders, AOT, Compose. | #build
refresh | Install and update | Self-update, caches, config. | #install-and-update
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
<summary>Tunnel works but connections fail</summary>

Force the other tunnel implementation for one run:

```sh
XCROSS_TUNNEL_MODE=userspace xcross flutter run   # or kernel
```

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
<summary><code>ld64.lld: error: duplicate symbol</code> with two static copies of a library</summary>

When dead stripping is enabled, xcross passes `-dead_strip --dead-strip-duplicates` so LLD checks for duplicates after removing unreachable code, like Apple's linker. Xcode project targets default to `DEAD_CODE_STRIPPING = YES`. Setting it to `NO` disables both flags.

If the symbol is used, LLD can still reject the link. Check the two `defined in` lines for a library compiled from source and also bundled inside a static `.xcframework`. Link just one copy if possible. If both are required, give one copy a distinct C++ namespace (for example, compile the source copy and its callers with `-Dsimdutf=package_simdutf`).

</details>

<details>
<summary>Swift too old, or parse errors inside a system module</summary>

Since 2.0, Linux and Windows need a swift.org toolchain 6.4+ (Xcode 27 SDKs use interfaces older compilers reject), and `setup`, `sdk install` and the doctors refuse older ones. Install it (`swiftly install latest`), then rerun `xcross sdk install <Xcode.xip>` so the SDK matches.

</details>

<details>
<summary>"this SDK is not supported by the compiler" after changing Swift</summary>

The SDK is patched against the Swift toolchain selected at install time. `swiftly use`, `mise use` or a distro upgrade breaks the pairing, even when both version strings look identical (an Apple build vs a swift.org build). Select the original toolchain, or reinstall:

```sh
xcross sdk install ~/Downloads/Xcode.xip
```

</details>

<details>
<summary>Warning: re-run <code>xcross sdk install</code> once (back-deployment libraries)</summary>

Since 2.1.0 the SDK keeps Swift back-deployment libraries such as `libswiftCompatibilitySpan.dylib`. An SDK installed earlier lacks them. Rerun `xcross sdk install`.

</details>

<details>
<summary><code>pymobiledevice3</code> or Python missing</summary>

xcross no longer installs `pymobiledevice3` at runtime. Run `xcross setup`, which installs it through `pipx` on Linux, or set `tools.pymobiledevice3` in the [configuration](configuration.md) to an existing binary. Windows needs Python 3 first.

</details>

<details>
<summary>"no python >= 3.13 with pymobiledevice3 found"</summary>

Fixed in 2.0.4: xcross finds the interpreter a pipx or virtualenv install of `pymobiledevice3` runs on. Run `xcross update`.

</details>

<details>
<summary>FVM or puro Flutter SDK not picked up</summary>

xcross does not detect version managers. Pin the SDK per project:

```yaml
# xcross_project.yaml, or under xcross: in pubspec.yaml
roots:
  flutterSdk: .fvm/flutter_sdk
```

</details>

<details>
<summary>Linux: "Circular swiftly proxy invocation"</summary>

Run `swift -print-target-info` to check the toolchain selected by swiftly. If it works but xcross still selects the shim, run `xcross update` and check again with `xcross flutter doctor`.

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
<summary>"Saved Apple ID session uses local Android ADI anisette, which is no longer supported"</summary>

Remove `--adi-library-dir` from your command. Apple ID sign-in uses [remote anisette](authentication.md#remote-anisette). Sign in again:

```sh
xcross auth --apple-id you@example.com
```

`xcross auth clean` also removes leftover ADI libraries from the config directory.

</details>

<details>
<summary>Apple ID login fails with <code>-20970</code> or <code>-29004</code> although the password is right</summary>

Since late December 2026 Apple answers this way, before it checks the password, to sign-ins from xcross 2.4.1 and older. Update xcross and sign in again:

```sh
xcross update
xcross auth --apple-id you@example.com
```

If `-20970` ("Your account information was entered incorrectly") remains, check the email address: Apple gives the same answer for an account that does not exist.

</details>

<details>
<summary>Apple ID login rejected (<code>-80045</code>, <code>-80046</code>) or the anisette server is down</summary>

Apple rejects clients whose anisette does not match. xcross uses the Omnisette server `https://mac-ani.jkcoxson.com` by default. Point it at another omnisette-server v3 deployment, self-hosted or public:

```sh
xcross auth --apple-id you@example.com --anisette-url https://anisette.example.com
# or for every command:
export XCROSS_ANISETTE_URL=https://anisette.example.com
```

See [Remote anisette](authentication.md#remote-anisette). An App Store Connect API key needs no anisette at all.

</details>

<details>
<summary>"Development certificate serial ... is not on the team after issuance"</summary>

Fixed in 2.0.8: xcross matches the serial locally because Apple's filter returns an empty page. Run `xcross update`.

</details>

<details>
<summary>Session lost every run in a container or CI image</summary>

Saved sessions are bound to the machine id, which some containers regenerate on every start. Set `XCROSS_SESSION_BINDING=key-only` so the config directory stays valid with its `local.key`. See [Environment variables](environment-variables.md).

</details>

## Build

<details>
<summary>Flutter iOS plugin podspec fails to build</summary>

With `ios/Podfile`, check the [CocoaPods setup](requirements.md#cocoapods) and the `pod install` output. Without it, on Windows and Linux, check the [supported podspec inputs](flutter-plugins.md#cocoapods-only-plugins). For an incompatible dependency, compare the plugin’s constraints with `ios/Podfile.lock` and the installed version in `ios/Pods`. For a pod that needs Ruby scripts, use a plugin release with `Package.swift`.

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
<summary>Profile or release build cannot find an AOT compiler</summary>

On Linux and Windows xcross downloads the iOS `gen_snapshot` that [xcross_gen_snapshot](https://github.com/arxdeus/xcross_gen_snapshot) publishes for your Flutter version. `xcross flutter doctor` says whether it is shipped, cached, pinned, published or missing. Fetch it while online, or pin your own under `ios_gen_snapshot` in the [configuration](configuration.md#ios_gen_snapshot):

```sh
xcross flutter precache --mode release
```

AOT applies to device builds. A profile or release build for `--target-platform simulator` stops earlier with "mode is not supported for simulators", as in Flutter itself. See [Build modes and targets](flutter-build.md#build-modes-and-targets).

A manifest written for a newer xcross asks you to run `xcross update`.

</details>

<details>
<summary><code>--obfuscate</code> rejected</summary>

It requires `--split-debug-info <dir>`, and both apply only to profile and release builds.

</details>

<details>
<summary>Native assets: "Failed to find clang with xcrun"</summary>

Run `xcross update`, then `xcross config validate`. Check for an `environment.PATH` entry that shadows the `clang`, `clang++` or `ld64.lld` selected by `xcross flutter doctor`.

</details>

<details>
<summary>"call to main actor-isolated static method 'register(with:)'"</summary>

A plugin's `register(with:)` is `@MainActor`. Fixed in 2.1.3, which isolates the generated plugin registrant to the main actor. Run `xcross update`.

</details>

<details>
<summary>No logs or hot reload with Flutter 3.50 ("was not upgraded to websocket")</summary>

Dart 3.14's VM Service rejects non-loopback hosts. Since 2.1.2 xcross passes `--disable-service-origin-check`, and falls back to device log output if hot reload still cannot start. Run `xcross update`.

</details>

<details>
<summary>GNU strip: "file format not recognized" on a native asset</summary>

Fixed in 2.0.9: release and profile builds strip native asset frameworks with `llvm-strip`. Run `xcross update`.

</details>

<details>
<summary>Compose: "No pinned SHA-256 digest" or "HTTP 404" for Kotlin/Native</summary>

Update xcross and run `xcross compose setup` if it asks for a pinned digest or rejects Kotlin 2.5.0 because `macos-x86_64` is missing. Linux and Windows now download the `macos-aarch64` archive directly for the iOS libraries. If setup still fails, check the Kotlin version and the Maven Central URL in the error.

</details>

<details>
<summary>Compose: the app shows only the text of a Swift package such as "lottie-spm"</summary>

xcross compiles the sources in the Xcode app target. If it selects the wrong app, specify the iOS folder and entry point explicitly:

```sh
xcross compose run --ios-app-dir app/iosApp --entry swift
```

</details>

<details>
<summary>Compose: a Swift import fails before the Kotlin compile</summary>

Imports in a SwiftUI host are checked against the Darwin SDK and the declared Swift packages, with `file:line`. For pods, check the [host Podfile and CocoaPods installation](requirements.md#cocoapods). Implementation-detail modules such as `SwiftUICore` must be imported through their public module (`SwiftUI`). `xcross compose doctor` lists them under `Swift imports`.

</details>

<details>
<summary>Compose: an image set or icon is missing from <code>Assets.car</code></summary>

An image that cannot be decoded is left out with a warning naming the file. SVG and PDF images are rasterized at 1x, 2x and 3x and the document is stored too, like actool. Features xcross cannot draw, such as SVG text, are reported once per file. Re-export the file, or convert it to PNG.

</details>

<details>
<summary>Compose rebuilds are slow</summary>

The first Kotlin/Native build is slow (a whole-program compile). Later unchanged builds skip `konanc`. Use `xcross compose run --watch`.

</details>

<details>
<summary>Stale build output</summary>

`xcross flutter clean` or `xcross compose clean` clears this project's xcross caches. `xcross sdk clean` removes the Darwin SDK. See [Caching](caching.md).

</details>

<details>
<summary>Compose dependency cache build crashes or runs out of memory</summary>

Each `konanc` can peak near 3.5 GB. Lower parallelism with `XCROSS_KONAN_CACHE_JOBS=1`, or skip dependency caches with `XCROSS_NO_KONAN_CACHE=1`.

</details>

## Install and update

<details>
<summary><code>update only works on a binary installed by install.sh or install.ps1</code></summary>

You are running a build from a source checkout. Reinstall with the installer, or rebuild from source.

</details>

<details>
<summary><code>could not determine the latest xcross release</code></summary>

GitHub was unreachable or rate-limited. Set `GITHUB_TOKEN` to raise the limit. See [Updates](updates.md).

</details>

<details>
<summary>Disk is filling up with Flutter caches</summary>

```sh
xcross cache prune --dry-run
xcross cache prune
```

Kotlin/Native in `~/.konan` is shared with Gradle and never pruned. See [Caching](caching.md).

</details>

<details>
<summary>Config errors: <code>Unknown key</code>, <code>must be an absolute path</code>, <code>is not allowlisted</code></summary>

The config file is strict on purpose. See the message table in [Configuration](configuration.md#troubleshooting), then run `xcross config validate`.

</details>

<details>
<summary>The command hangs after it finished</summary>

Fixed in 2.0.2: a leftover socket, timer or child process no longer keeps the CLI alive. Run `xcross update`.

</details>

## Related

```cards
help | FAQ | Short answers about hosts, accounts and limits. | faq.md
code | CLI reference | Every command and flag. | cli.md
code | Environment variables | Knobs for one run. | environment-variables.md
archive | Caching | Clean and prune safely. | caching.md
```

Still stuck? [Open an issue](https://github.com/arxdeus/xcross/issues) with the `-v` log, host OS and iOS version.
