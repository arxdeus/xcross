---
title: dn build
description: Build a DartNative iOS app or IPA, choose a target and flavor, and configure licensing and signing.
---

Run `xcross dn build` from your [DartNative app directory](dartnative.md). By default it runs `dn pub get` and builds an **unsigned debug `.app` for iPhone**. You don't need a connected phone. The command prints the output path when it finishes.

```sh tab="iPhone"
xcross dn build
```

```sh tab="Simulator"
xcross dn build --target-platform simulator
```

The simulator target builds a debug app only. It doesn't start a simulator, and you can't install that bundle on an iPhone. Use [dn run](dartnative-run.md) to launch a debug build on a real device.

## Licensing and device builds

For a standard debug build with the default flavor, use your existing DartNative license configuration. Profile and release builds require the vendor's `gen_snapshot` compiler matched to your DartNative engine. Check it with [dn doctor](dartnative-doctor.md).

For a **personal app**, pass your license explicitly for profile and release builds. Do the same for debug builds with native hooks, a non-default flavor or a define beginning with `FLUTTER_APP_FLAVOR`. Save a private JSON file **outside the repository**, for example `../license.json`:

```json
{
  "DN_LICENSE_KEY": "your-key"
}
```

Replace `your-key` with your own license key. The examples assume the app directory is the repository root. If your app is in a subdirectory, use the absolute path to the private file instead of `../license.json`. For a **team app**, use `dn login` instead and omit the license file from the examples.

## Build an IPA

```sh
xcross dn build --release --ipa --dart-define-from-file ../license.json
```

`--ipa` packages the app without signing it. A DartNative license and an Apple signing identity serve different purposes. To sign for a development device, [sign in to Apple](authentication.md) and add `--sign`:

```sh
xcross dn build --release --ipa --sign -d "My iPhone" --dart-define-from-file ../license.json
```

Use `-u` with a known UDID instead of `-d` if the device isn't connected. For TestFlight, use `--release --ipa --export-method app-store` with an [App Store Connect API key](distribution.md). To put the app directly on a connected phone, use [dn install](dartnative-install.md).

## Build settings

| Option | Use it to |
| --- | --- |
| `-t`, `--target lib/other.dart` | Select a Dart entry point instead of `lib/main.dart`. Don't pass the path as a positional argument. |
| `--flavor staging` | Override `dartnative.default-flavor` for the iOS configuration and assets. `--dart-define=FLUTTER_APP_FLAVOR=...` changes only the value visible to Dart. |
| `--dart-define=KEY=VALUE` | Set a compile-time value. Use `--dart-define-from-file` to load JSON or `.env` values. |
| `--build-name 1.2.0 --build-number 42` | Set the iOS version and build number, also available to Dart as `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER`. |
| `--no-pub` | Skip `dn pub get` when dependencies are already up to date. |
| `--obfuscate --split-debug-info build/symbols` | Obfuscate a profile or release build. Keep the matching symbols to decode stack traces. |

Native hooks use the SDK's configured `build-dir`. For a Live Activities widget using `dartnative_live_activities` 0.1.2, keep the widget's separate CocoaPods target and set the minimum iOS version to 16.1 or later in both the project and the Podfile.

Run `xcross dn build --help` for all options.
