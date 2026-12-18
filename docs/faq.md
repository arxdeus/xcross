---
title: FAQ
description: Short answers about xcross - frameworks, hosts, Apple accounts, devices, CI and limits.
---

Short answers, grouped. Each links to the page with the full story.

```cards
help | Basics | Frameworks, hosts, iOS versions. | #basics
key | Accounts | Apple ID, API keys, offline. | #accounts-and-signing
package | Builds | Release, AOT, plugins, Compose. | #builds
settings | Operations | CI, caches, updates, config. | #operations
```

## Basics

<details>
<summary>Which frameworks are supported?</summary>

[Flutter](flutter-run.md) and [DartNative](dartnative.md) support hot reload. [Compose Multiplatform](compose-run.md) and [Swift or Xcode projects](swift.md) support rebuilding and relaunching with `--watch`.

</details>

<details>
<summary>Do I need a Mac or Xcode?</summary>

xcross can extract the iOS SDK from `Xcode.xip` without installing or running Xcode. You are solely responsible for complying with [Apple’s SDK license](https://www.apple.com/legal/sla/docs/xcode.pdf), which prohibits using the iOS SDK on non-Apple-branded hardware.

</details>

## Builds

<details>
<summary>Does it build Flutter release and profile (AOT)?</summary>

Yes, since 2.0.3, on Linux, Windows and macOS, x64 and arm64. Flutter publishes its iOS AOT compiler (`gen_snapshot`) for macOS only. On Linux and Windows xcross downloads the compiler [xcross_gen_snapshot](https://github.com/arxdeus/xcross_gen_snapshot) builds for each Flutter release, which produced output byte-identical to Flutter's own on the reference app. xcross checks the engine revision and both digests before using it.

```sh
xcross flutter build --release --ipa
xcross flutter install          # release by default, in the next release (after 2.1.3)
```

Pin your own compiler with `ios_gen_snapshot` in the [configuration](configuration.md#ios_gen_snapshot). For the Simulator target, see the next question.

</details>

<details>
<summary>Can I build release or profile (AOT) for the Simulator?</summary>

No, and neither can Flutter on a Mac. Flutter's simulator engines are JIT runtimes in every mode, and `flutter build ios --simulator --release` fails with "Release mode is not supported for simulators." xcross stops with the same error: `Release mode is not supported for simulators. Build for a device or use --debug.`. Use `--debug` for the Simulator, and build profile or release for a device. See [Build modes and targets](flutter-build.md#build-modes-and-targets).

</details>

<details>
<summary>Why are my Windows AOT snapshots not byte-identical to a Mac build?</summary>

A CRLF checkout of the Flutter SDK shifts the source offsets snapshots record. Clone Flutter with `git config --global core.autocrlf false` for identical output. A CRLF checkout still works.

</details>

<details>
<summary>Why no hot reload for Compose?</summary>

Kotlin/Native compiles ahead of time. JetBrains' Compose Hot Reload is JVM-only. xcross gives you `--watch` with cached rebuilds instead.

</details>

<details>
<summary>Which iOS versions?</summary>

iOS 17+, on a physical iPhone. `flutter build --target-platform simulator` builds a debug Simulator `.app` on any host, but xcross does not run or launch on the Simulator. Device builds support debug, profile and release.

</details>

<details>
<summary>Does WSL work?</summary>

Yes. Attach the iPhone with [usbipd-win](https://github.com/dorssel/usbipd-win), then use it like Linux.

</details>

## Accounts and signing

<details>
<summary>Does a free Apple ID work? Is it safe?</summary>

Yes, a free account works. Use a separate one anyway, just in case. Your password is never stored: `xcross auth` performs the login handshake locally and keeps only the resulting session token.

</details>

<details>
<summary>What is anisette and who sees it?</summary>

Apple ID login needs anisette data, a device attestation. xcross gets it from an Omnisette server, by default `https://mac-ani.jkcoxson.com`. You can self-host one and pass `--anisette-url` or `XCROSS_ANISETTE_URL`. An App Store Connect API key needs none. See [Remote anisette](authentication.md#remote-anisette).

</details>

<details>
<summary>Why can an API key do less than an Apple ID?</summary>

Only for App Groups. The public App Store Connect API has no App Groups resource, so a key cannot create one. Attach a group once at developer.apple.com and pass `XCROSS_APP_GROUP=group.your.id`. See [App extensions](app-extensions.md).

</details>

<details>
<summary>Can I run without a network?</summary>

Yes, after the first online run of an app on that device. xcross signs from the cached certificate and profile when Apple is unreachable or the session expired. `XCROSS_OFFLINE=1` skips Apple entirely. See [Working offline](authentication.md#working-offline).

</details>

<details>
<summary>Why did my bundle id get an <code>XCR-</code> prefix?</summary>

App IDs are global, so the prefixed id never collides with another team. On the first device run xcross asks whether you want the original id instead (needed for Sign in with Apple, push, passkeys) and saves the answer as `bundle_id`. See [CLI reference](cli.md#app-id-on-first-device-run).

</details>

<details>
<summary>Does it run on ARM64 hosts?</summary>

Yes, Windows ARM64 and Linux arm64 for Flutter. Compose needs an x64 host because Kotlin/Native doesn't publish ARM64 Windows or Linux compilers.

</details>

## Operations

<details>
<summary>Where did <code>xcross doctor</code> and <code>xcross clean</code> go?</summary>

2.0 split them per framework: `flutter doctor` / `compose doctor`, and `flutter clean` / `compose clean` / `sdk clean`. `auth clear` is now `auth clean`.

</details>

<details>
<summary>Can I use it in CI?</summary>

Yes, for building and signing. The official [GitHub Action, GitLab component and fastlane plugin](ci.md) install xcross, the toolchain and a cached Darwin SDK, then build. Signing on CI needs an App Store Connect API key and your [saved signing identity](ci.md#signing-identity). Development signing also needs `-u <UDID>` and a saved `bundle_id` choice. For TestFlight, use `--export-method app-store` without a device selector and `xcross upload` after the build. See [Distribution](distribution.md). Builds need no device: `xcross flutter build` and `compose build` produce unsigned output, and `xcross flutter precache` fills the caches into the image. The update hint is off when `CI` is set. If the image regenerates its machine id, set `XCROSS_SESSION_BINDING=key-only`. Running on a device still needs a connected phone, and the tunnel an elevated shell.

</details>

<details>
<summary>CocoaPods plugins?</summary>

With `ios/Podfile`, Flutter runs [CocoaPods](requirements.md#cocoapods). Otherwise, Flutter iOS builds on Windows and Linux prefer `Package.swift` but also accept [supported plugin podspecs](flutter-plugins.md#cocoapods-only-plugins).

</details>

<details>
<summary>How do I pick one of several iPhones?</summary>

`-u <UDID>` or `-d <name>`. Without them you get a picker.

</details>

<details>
<summary>Where is my config and login stored?</summary>

In the xcross config directory: `%APPDATA%\xcross` on Windows, `$XDG_CONFIG_HOME/xcross` or `~/.config/xcross` on Linux and macOS. Caches live under `~/.cache/xcross` (`%LOCALAPPDATA%\xcross` on Windows). See [Caching](caching.md).

</details>

<details>
<summary>How do I free disk space?</summary>

`xcross cache prune` removes Flutter engine artifacts and compilers for Flutter versions you no longer use. `flutter clean` and `compose clean` clear one project. Kotlin/Native in `~/.konan` is shared with Gradle and never pruned. See [Caching](caching.md).

</details>

<details>
<summary>How do I update, and is it safe?</summary>

`xcross update`. The archive is checked against the release's `SHA256SUMS.txt` before anything is touched, the swap is atomic, and a failure restores the previous version. Releases carry SLSA provenance you can verify with `gh attestation verify`. See [Updates](updates.md).

</details>

<details>
<summary>How do I turn off the "update available" line?</summary>

Set `XCROSS_NO_UPDATE_CHECK=1`. It is already off in CI, without a terminal, under `sudo` and in builds from source.

</details>

<details>
<summary>How do I use a Flutter SDK from FVM or puro?</summary>

In the next release (after 2.1.3) xcross no longer detects version managers. 2.1.3 still finds `.fvm/flutter_sdk`. Set `roots.flutterSdk: .fvm/flutter_sdk` in `xcross_project.yaml` or under `xcross:` in `pubspec.yaml`. See [Project settings](configuration.md#project-settings).

</details>

<details>
<summary>Can I hide commands like <code>update</code> on managed machines?</summary>

Yes. `excluded_commands: ["update", "setup"]` in the [configuration](configuration.md) removes them from help, completion and dispatch.

</details>

<details>
<summary>What do I rerun after a reboot?</summary>

Only `xcross tunnel`. Setup, SDK and auth are one-time.

</details>

## Related

```cards
wrench | Troubleshooting | Symptom by symptom fixes. | troubleshooting.md
code | CLI reference | Every command and flag. | cli.md
settings | Configuration | The config file and project settings. | configuration.md
```

Not here? Try [Troubleshooting](troubleshooting.md).
