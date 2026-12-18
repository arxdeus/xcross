---
title: dn run
description: Launch your DartNative app on a connected iPhone, select a device and hot reload Dart changes.
---

`xcross dn run` builds, signs, installs and launches your app on a physical iPhone running iOS 17 or later. It starts a debug session by default. To open the app later without a debugger, use [dn install](dartnative-install.md) instead.

## Start a debug session

1. [Connect and trust your iPhone](devices.md), then enable Developer Mode.
2. Run `xcross auth` to [sign in for Apple code signing](authentication.md). Check your [DartNative license](dartnative-build.md#licensing-and-device-builds) separately.
3. Open two terminals. Keep the [device tunnel](tunnel.md) running in the first while you work in the second.

**Terminal 1** (administrator PowerShell on Windows or `sudo xcross tunnel` on Linux):

```sh
xcross tunnel
```

**Terminal 2**, in your app directory:

```sh
xcross dn run
```

## Hot reload

Edit a Dart file, save it and press a key in the **run** terminal, not the tunnel terminal.

```keys
r | Hot reload Dart changes while keeping app state
R | Hot restart and reset app state
q | Quit the session
```

If you change native iOS code or plugins, quit and run the command again to rebuild. After changing dependencies, run `dn pub get` before using `--no-pub`.

## Choose a device

Use `xcross inspect devices` to find the device name or ID. Select one with `-d`, or pass a UDID with `-u`. `--usb` and `--wifi` restrict discovery to one connection type.

```sh
xcross dn run --usb -d "My iPhone"
```

For a [paired phone over Wi-Fi](wireless.md), start `xcross tunnel --wifi` in the first terminal and run `xcross dn run --wifi` in the second. `dn run` doesn't launch a simulator.

## Profile or release

Use a profile build to measure performance or a release build to try the optimized app. Neither mode supports hot reload or hot restart. Both require the [matching compiler and license](dartnative-build.md#licensing-and-device-builds).

```sh
xcross dn run --profile --dart-define-from-file ../license.json
xcross dn run --release --dart-define-from-file ../license.json
```

If the session won't start, run [dn doctor](dartnative-doctor.md) in the app directory and check the [tunnel troubleshooting steps](tunnel.md).
