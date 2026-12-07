---
title: IDE integration
description: One command sets up VS Code or JetBrains to run, hot reload and debug on an iPhone.
---

One command per project, per IDE. Both drive the same debug adapter as the CLI.

```flow
code | Your IDE | F5 / Debug
bug | xcross DAP | `xcross flutter dap`
zap | VM Service | breakpoints · reload
smartphone | iPhone | running app
```

> [!NOTE]
> IDE debugging (breakpoints, DevTools, hot reload buttons) is **Flutter** only today. Compose apps run from the terminal with [`xcross compose run --watch`](compose.md).

## Setup

```sh tab="VS Code"
xcross ide vscode
# then press F5 on "xcross: iOS device"
```

```sh tab="JetBrains"
xcross ide idea
# install LSP4IJ, then Debug "xcross: iOS device"
```

## What each writes

```matrix
File | VS Code | JetBrains
`.vscode/xcross_dap.dart` shim | yes | no
`.vscode/launch.json` (merged) | yes | no
`.vscode/settings.json` (merged) | yes | no
`.run/xcross_ios_device.run.xml` | no | yes: never overwritten
```

## Good to know

```cards
layers | Coexists with Flutter | Configs without `"xcross": true` go to Flutter's own adapter.
smartphone | Several iPhones | Add `"args": ["--udid", "<UDID>"]` to the launch entry. Re-runs keep it.
refresh | After upgrading xcross | Re-run `xcross ide vscode` to refresh the shim path.
alert | JetBrains Run button | Don't use Flutter's own button. It calls `flutter run`, which fails off-macOS.
```
