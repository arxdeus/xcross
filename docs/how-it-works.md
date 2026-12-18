---
title: How it works
description: Choose between building, installing and running an iOS app, and see when you need signing credentials or a device tunnel.
---

Choose the command for the result you need. Replace `dn` in the examples with `flutter`, `compose` or `swift` for your project. Each framework has its own [build options](cli.md).

| Goal | Example | Result |
| --- | --- | --- |
| Check your setup | `xcross dn doctor` | A report on your tools, project and device. No build. |
| Create a bundle | `xcross dn build` | An unsigned `.app` by default. Add `--ipa` for an archive. |
| Open the app later | `xcross dn install` | A signed app on your phone, without starting a debug session. |
| Edit and test | `xcross dn run` | A running app and an attached terminal session. |

## Build without a phone

Install the [host tools](setup.md), [Darwin SDK](darwin-sdk.md) and [project dependencies](packages.md) first. Run the build command in your app directory. The output path appears in the terminal.

An `.app` is a directory containing the executable and resources. An `.ipa` is a packaged app for a device. Packaging alone doesn't sign the app. Use `--sign` for development or follow the [distribution guide](distribution.md) for TestFlight.

For an iOS Simulator bundle, select [the simulator target](architecture.md#choose-an-ios-target). You need macOS to launch the Simulator. An iPhone requires a device build.

## Install on a phone

[Sign in](authentication.md), connect and unlock the phone, then trust the computer. To install a device app you already built, pass the path printed by the build command:

```sh
xcross install ./MyApp.ipa
```

Over USB, installation alone doesn't need a tunnel. If you want to open a Flutter or DartNative app from the Home Screen, choose a release build. Debug builds need a debugger.

## Launch and edit

Start [the tunnel](tunnel.md) in one terminal and leave it open. In a second terminal, run the command for your project:

```cards
flutter | Flutter | `xcross flutter run` for hot reload and debugging. | flutter-run.md
code | DartNative | `xcross dn run` for hot reload and hot restart. | dartnative-run.md
kotlin | Compose | `xcross compose run --watch` for rebuilds and relaunches. | compose-run.md
code | Swift | `xcross swift run --watch` for SwiftPM and Xcode apps. | swift.md#watch-mode
```

xcross signs the app for the selected phone, installs it and launches it. If more than one device appears, [select a device](devices.md#selecting-a-device) with `-d` or `-u`.

## Offline after the first run

Once the SDK, dependencies and signing credentials are cached, you can often build and run offline. A new device, dependency or expired profile may require a connection. See [Working offline](authentication.md#working-offline) and [Caching](caching.md).

## Related

```cards
cpu | Hosts and targets | Choose the right build for your device. | architecture.md
package | Project dependencies | Prepare plugins and native dependencies. | packages.md
shield | Security | Credentials, verification and network endpoints. | security.md
play | Quick start | From zero to a running app. | quick-start.md
```
