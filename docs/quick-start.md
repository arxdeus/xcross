---
title: Quick start
description: From an installed xcross to a running Flutter, Compose Multiplatform, or Swift / Xcode app on a real iPhone.
---

Assumes xcross is [installed](installation.md). Pick your framework once, and every tab on the site follows.

## 1. One-time setup

```steps tab="Flutter"
Install host tools | xcross setup
Extract the iOS SDK | xcross sdk install ~/Downloads/Xcode.xip | You are solely responsible for complying with [Apple’s SDK license](darwin-sdk.md#install), which prohibits SDK use on non-Apple-branded hardware.
Sign in | xcross auth --apple-id you@example.com | A free Apple ID works. See [Authentication](authentication.md).
```

```steps tab="Compose"
Install host tools | xcross setup
Install Kotlin/Native helpers | xcross compose setup | Needs JDK 21+.
Extract the iOS SDK | xcross sdk install ~/Downloads/Xcode.xip | You are solely responsible for complying with [Apple’s SDK license](darwin-sdk.md#install), which prohibits SDK use on non-Apple-branded hardware.
Sign in | xcross auth --apple-id you@example.com | A free Apple ID works. See [Authentication](authentication.md).
```

```steps tab="Swift"
Install host tools | xcross setup
Extract the iOS SDK | xcross sdk install ~/Downloads/Xcode.xip | You are solely responsible for complying with [Apple’s SDK license](darwin-sdk.md#install), which prohibits SDK use on non-Apple-branded hardware.
Sign in | xcross auth --apple-id you@example.com | A free Apple ID works. See [Authentication](authentication.md).
Create an app (optional) | xcross swift new MyApp | Or run inside an existing `.xcodeproj`, `.xcworkspace` or `Package.swift` folder.
```

## 2. Check everything

```sh tab="Flutter"
xcross flutter doctor
```

```sh tab="Compose"
xcross compose doctor
```

```sh tab="Swift"
xcross swift doctor
```

Read-only, from your project root. Checks the project, toolchain, SDK, auth and devices, grouped by section. Fix anything red. Every check is explained in [flutter doctor](flutter-doctor.md).

## 3. Connect and run

```steps tab="Flutter"
Start the tunnel (once per reconnect) | xcross tunnel | Admin PowerShell on Windows, `sudo` on Linux. Add `--wifi` for [wireless](wireless.md).
Run with hot reload | xcross flutter run
```

```steps tab="Compose"
Start the tunnel (once per reconnect) | xcross tunnel | Admin PowerShell on Windows, `sudo` on Linux. Add `--wifi` for [wireless](wireless.md).
Run with the restart loop | xcross compose run --watch
```

```steps tab="Swift"
Start the tunnel (once per reconnect) | xcross tunnel | Admin PowerShell on Windows, `sudo` on Linux. Add `--wifi` for [wireless](wireless.md).
Run with the restart loop | xcross swift run --watch
```

The first build downloads the engine artifacts for your Flutter version and compiles any [native plugins](flutter-plugins.md), so it takes longer than the ones after it. With `ios/Podfile`, [set up CocoaPods](requirements.md#cocoapods) first. Otherwise, on Windows and Linux, xcross can translate supported plugin podspecs into Swift packages.

## While it runs

```keys tab="Flutter"
r | Hot reload
R | Hot restart
q / Ctrl-C | Quit
```

```keys tab="Compose"
r | Rebuild, reinstall, relaunch
q | Quit
```

```keys tab="Swift"
r | Rebuild if watched files changed, reinstall, relaunch
q | Quit
```

> [!TIP]
> Several iPhones? You get a picker. In CI, pass `-u <UDID>`.

How `r` and `R` work under the hood: [Hot reload](hot-reload.md).

On the first device run xcross asks whether to register the **original** bundle id or an `XCR-` prefixed one, and saves the answer as `bundle_id` in your project. Commit it so CI and IDE runs agree. See [App ID on first device run](cli.md#app-id-on-first-device-run).

After that first online run, the app keeps signing and installing without a network. See [Working offline](authentication.md#working-offline).

## 4. Ship a build (optional)

```sh tab="Flutter"
xcross flutter install                    # release AOT, stays on the phone (after 2.1.3)
xcross flutter build --release --ipa      # unsigned .ipa in build/xcross-ios/
```

```sh tab="Compose"
xcross compose build
```

```sh tab="Swift"
xcross swift install                             # release build, stays on the phone
xcross swift build --configuration release --ipa # unsigned .ipa in build/xcross-ios/
```

Profile and release builds need the iOS AOT compiler. `xcross flutter precache` fetches it ahead of time. See [flutter build](flutter-build.md).

## Next

```cards
play | flutter run | Flavors, defines, devices, build modes. | flutter-run.md
package | flutter build | `.app`, `.ipa`, install, precache, clean. | flutter-build.md
code | IDE debugging | F5, breakpoints, DevTools. | ide-integration.md
wifi | Go wireless | Pair once, drop the cable. | wireless.md
kotlin | Compose guide | Watch mode, caching, limits. | compose.md
code | Swift & Xcode | Native Xcode projects, SwiftPM apps, simulator builds. | swift.md
wrench | Troubleshooting | When a step fails. | troubleshooting.md
```
