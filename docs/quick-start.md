---
title: Quick start
description: From an installed xcross to a running Flutter or Compose Multiplatform app on a real iPhone.
---

Assumes xcross is [installed](installation.md). Pick your framework once, and every tab on the site follows.

## 1. One-time setup

```steps tab="Flutter"
Install host tools | xcross setup
Extract the iOS SDK | xcross sdk install ~/Downloads/Xcode.xip | Takes a while. See [Darwin SDK](darwin-sdk.md).
Sign in | xcross auth --apple-id you@example.com | A free Apple ID works. See [Authentication](authentication.md).
```

```steps tab="Compose"
Install host tools | xcross setup
Install Kotlin/Native helpers | xcross compose setup | Needs JDK 21+.
Extract the iOS SDK | xcross sdk install ~/Downloads/Xcode.xip | Takes a while. See [Darwin SDK](darwin-sdk.md).
Sign in | xcross auth --apple-id you@example.com | A free Apple ID works. See [Authentication](authentication.md).
```

## 2. Check everything

```sh tab="Flutter"
xcross flutter doctor
```

```sh tab="Compose"
xcross compose doctor
```

Read-only, from your project root. Checks the project, toolchain, SDK, auth and devices, grouped by section. Fix anything red.

## 3. Connect and run

```steps tab="Flutter"
Start the tunnel (once per reconnect) | xcross tunnel | Admin PowerShell on Windows, `sudo` on Linux. Add `--wifi` for [wireless](wireless.md).
Run with hot reload | xcross flutter run
```

```steps tab="Compose"
Start the tunnel (once per reconnect) | xcross tunnel | Admin PowerShell on Windows, `sudo` on Linux. Add `--wifi` for [wireless](wireless.md).
Run with the restart loop | xcross compose run --watch
```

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

> [!TIP]
> Several iPhones? You get a picker. In CI, pass `-u <UDID>`.

On the first device run xcross asks whether to register the **original** bundle id or an `XCR-` prefixed one, and saves the answer as `bundle_id` in your project. Commit it so CI and IDE runs agree. See [App ID on first device run](cli.md#app-id-on-first-device-run).

After that first online run, the app keeps signing and installing without a network. See [Working offline](authentication.md#working-offline).

## Next

```cards
code | IDE debugging | F5, breakpoints, DevTools. | ide-integration.md
wifi | Go wireless | Pair once, drop the cable. | wireless.md
kotlin | Compose guide | Watch mode, caching, limits. | compose.md
wrench | Troubleshooting | When a step fails. | troubleshooting.md
```
