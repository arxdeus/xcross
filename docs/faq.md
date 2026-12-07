---
title: FAQ
description: Short answers about xcross - frameworks, hosts, Apple accounts, devices, CI and limits.
---

<details>
<summary>Which frameworks are supported?</summary>

**Flutter** and **Compose Multiplatform**. Flutter gets hot reload and IDE debugging, Compose gets a fast rebuild loop. See [Compose](compose.md).

</details>

<details>
<summary>Do I need a Mac or Xcode?</summary>

No. You need an `Xcode.xip` file once, only as the source of the iOS SDK. Xcode is never installed or run.

</details>

<details>
<summary>Why no Flutter release / AOT builds?</summary>

Flutter's iOS `gen_snapshot` only runs on macOS. Debug (JIT) doesn't need it.

</details>

<details>
<summary>Why no hot reload for Compose?</summary>

Kotlin/Native compiles ahead of time. JetBrains' Compose Hot Reload is JVM-only. xcross gives you `--watch` with cached rebuilds instead.

</details>

<details>
<summary>Which iOS versions?</summary>

iOS 17+, on a physical iPhone. `flutter build --target-platform simulator` can produce an arm64 Simulator `.app` (verified on macOS ARM64), but there is no Simulator run mode.

</details>

<details>
<summary>Does WSL work?</summary>

Yes. Attach the iPhone with [usbipd-win](https://github.com/dorssel/usbipd-win), then use it like Linux.

</details>

<details>
<summary>Does a free Apple ID work? Is it safe?</summary>

Yes, a free account works. Use a separate one anyway, just in case. Your password is never stored.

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

<details>
<summary>Where did <code>xcross doctor</code> and <code>xcross clean</code> go?</summary>

2.0 split them per framework: `flutter doctor` / `compose doctor`, and `flutter clean` / `compose clean` / `sdk clean`. `auth clear` is now `auth clean`.

</details>

<details>
<summary>Can I use it in CI?</summary>

Partly. Use an App Store Connect API key and `-u <UDID>`, and commit the `bundle_id` saved by your first local run. The tunnel still needs an elevated shell and a connected phone.

</details>

<details>
<summary>CocoaPods plugins?</summary>

Skipped with a warning. Use plugins that ship `Package.swift`.

</details>

<details>
<summary>How do I pick one of several iPhones?</summary>

`-u <UDID>` or `-d <name>`. Without them you get a picker.

</details>

<details>
<summary>Where is my config and login stored?</summary>

`%APPDATA%\xcross` on Windows, `~/.config/xcross` on Linux.

</details>

<details>
<summary>What do I rerun after a reboot?</summary>

Only `xcross tunnel`. Setup, SDK and auth are one-time.

</details>

Not here? Try [Troubleshooting](troubleshooting.md).
