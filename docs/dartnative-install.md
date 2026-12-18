---
title: dn install
description: Install a release build or an existing DartNative iPhone app without starting a debug session.
---

`xcross dn install` signs and installs your app without launching it. The default is **release**, so you can open the app from the Home Screen after disconnecting the phone. For hot reload, use [dn run](dartnative-run.md).

## Install from source

Connect and unlock your [iPhone](devices.md), trust the computer and run `xcross auth` to [set up signing](authentication.md). You don't need `xcross tunnel` for USB installation.

Check the [release compiler and license requirements](dartnative-build.md#licensing-and-device-builds). From your app directory, run the command for your license type:

```sh tab="Personal app"
xcross dn install --usb --dart-define-from-file ../license.json
```

```sh tab="Team app"
dn login
xcross dn install --usb
```

Once installation finishes, tap the app icon on your iPhone. If iOS asks you to trust the developer, follow the [signing instructions](code-signing.md).

## Install an existing app

To skip the build, pass the path to a device `.app` directory. Replace the path and phone name with your own:

```sh
xcross dn install --app ./Runner.app -d "My iPhone"
```

- Don't combine `--app` with `--debug`, `--profile` or `--release`. The bundle already has a build mode.
- A simulator `.app` won't run on a physical device. For an `.ipa` archive, use [xcross install](cli.md#install).
- A debug build requires a debugger to launch. To open it from the Home Screen, rebuild in release mode.

## Select a phone

Run `xcross inspect devices` to list connected phones. Use `-d` for a device name or ID, or `-u` for a UDID. Use `--usb` for a cable or `--wifi` for a [paired wireless device](wireless.md).
