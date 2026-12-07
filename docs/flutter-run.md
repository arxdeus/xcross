---
title: flutter run
description: Build, sign, install, launch and hot reload a Flutter app on a real iPhone from Windows, Linux or macOS with one command.
---

`xcross flutter run` is the whole inner loop in one command. It builds the app, signs it with your Apple account, installs it, launches it over the iOS 17+ CoreDevice protocol and attaches hot reload.

```flow
package | Build | debug JIT by default
key | Sign | your `xcross auth` account
download | Install | onto the selected device
play | Launch | CoreDevice, suspended, then resumed
refresh | Hot reload | `r` and `R` in the terminal
```

```cards
zap | Debug (JIT) | The default. Hot reload and hot restart, DevTools, debugger. | hot-reload.md
cpu | Profile and release (AOT) | `--profile` or `--release` run AOT machine code, without hot reload. | flutter-build.md#build-modes-and-targets
smartphone | Any device | USB or Wi-Fi, by name, id or UDID. Several devices give a picker. | devices.md
settings | Flutter flags | `--flavor`, `-t`, `--dart-define`, `--dart-define-from-file`, `--route`. | #flags
```

## Usage

```sh
xcross tunnel             # once per reconnect, in its own terminal
xcross flutter run
```

Run it from the project root, the directory with `pubspec.yaml`. The tunnel is what CoreDevice launches over. Start it with admin rights (Administrator PowerShell on Windows, `sudo` on Linux) and leave it running. See [Tunnel](tunnel.md).

```sh tab="Debug"
xcross flutter run
```

```sh tab="Profile"
xcross flutter run --profile
```

```sh tab="Release"
xcross flutter run --release
```

```sh tab="Flavor"
xcross flutter run --flavor dev -t lib/main_dev.dart
```

```sh tab="Wi-Fi"
xcross flutter run --wifi
```

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross flutter run</div>

```text
✓ Resolving dependencies
✓ Building App.framework
✓ Building native assets
✓ Building Flutter plugins (Swift Package Manager)
✓ Compiling Runner
  App  com.example.app debug/JIT, hot reload
  ...
  Hot reload ready — r reload  ·  R restart  ·  q quit
```

</div>

## Build modes

Debug runs JIT with hot reload. `--profile` and `--release` run AOT-compiled machine code on the device, from any host. Pick at most one of `--debug`, `--profile`, `--release`. Passing two fails with `Choose only one of --debug, --profile or --release.`

```matrix
 | Debug (default) | Profile | Release
Code | JIT kernel | AOT machine code | AOT machine code
Hot reload, hot restart | yes | no | no
VM Service, DevTools | yes | yes | no
Log line | `debug/JIT, hot reload` | `profile/AOT` | `release/AOT`
```

In profile and release, `r` and `R` answer with `hot reload is not supported in <mode> mode: press Ctrl-C and run again after changing sources.` (with `profile` or `release` as the mode). AOT builds need the iOS `gen_snapshot`, see [AOT compiler](flutter-build.md#the-aot-compiler). The full mode and target matrix is in [Build modes and targets](flutter-build.md#build-modes-and-targets).

> [!NOTE]
> If the `frontend_server` snapshot is missing from the engine cache, a debug run still launches. xcross warns `frontend_server snapshot missing at <path>; hot reload disabled.` and the log line reads `debug/JIT, attached via CoreDevice`. Run `xcross flutter precache` to fetch the artifacts.

## Choosing the device

```sh tab="Picker"
xcross flutter run                         # one device: used, several: you pick
```

```sh tab="By name or id"
xcross flutter run -d "Jane's iPhone"
```

```sh tab="By UDID"
xcross flutter run -u 00008110-001A2B3C4D5E6F70
```

```sh tab="USB only"
xcross flutter run --usb
```

```sh tab="Wi-Fi only"
xcross flutter run --wifi
```

`-u/--udid` wins over `-d/--device-id`. `--usb` and `--wifi` win over `--device-connection`, which takes `attached`, `wireless` or `both` (default `both`). In CI or scripts, always pass `-u` so a second phone on the desk never changes the target. Pair a device for Wi-Fi first, see [Wireless](wireless.md).

> [!IMPORTANT]
> `run` launches through CoreDevice, which needs **iOS 17 or later**. Older devices are rejected by `xcross flutter doctor` with `runs iOS 16; iOS 17 or later is required.`

## Flavors, targets and defines

```sh
xcross flutter run \
  --flavor staging \
  -t lib/main_staging.dart \
  --dart-define API_URL=https://staging.example.com \
  --dart-define-from-file config/staging.json \
  --route /onboarding \
  -a --verbose-logs
```

- **`--flavor <name>`** selects the Xcode build configuration of that flavor (for example `Debug-staging`), so its bundle identifier, build settings and resources apply. It also sets the `FLUTTER_APP_FLAVOR` define, and flavored `assets:` entries in `pubspec.yaml` are filtered the way `flutter build` does.
- **`-t/--target`** is the entrypoint, default `lib/main.dart`.
- **`-D/--dart-define KEY=VALUE`** is repeatable. **`--dart-define-from-file`** takes a `.json` object or `.env`-style `KEY=VALUE` lines (blank lines and `#` comments are ignored, values with `=` survive byte-exact).
- **`--route`** passes `--route=<path>` to the app. **`-a/--dart-entrypoint-args`** passes extra arguments to `main()`, repeatable.

<details>
<summary>How dart-defines are merged</summary>

File entries come first and explicit `--dart-define` entries last, so the explicit value wins when a key repeats. xcross then appends, in flutter_tools' order: `FLUTTER_APP_FLAVOR`, `FLUTTER_BUILD_NAME`, `FLUTTER_BUILD_NUMBER` (from `pubspec.yaml` `version:`), and the `FLUTTER_VERSION` family read from the SDK's `bin/cache/flutter.version.json`.

Unlike flutter_tools, an explicit `FLUTTER_APP_FLAVOR` define is kept and wins over `--flavor`. The other framework keys are rejected with flutter_tools' wording, including `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER` set in the environment.

The same complete list feeds the kernel, the native-assets build and the hot reload compiler, so a reload never compiles against different defines than the launched app.

</details>

## How it works

```flow vertical
settings | Resolve | Flutter SDK, `flutter pub get`, bundle id, deployment target
package | Build | App.framework, native assets, SwiftPM plugins, Runner, `.app`
key | Sign | development profile for this device, in-process code signature
download | Install | over the device connection
play | Launch | CoreDevice launches suspended, gdb-remote attaches and resumes
refresh | Attach | VM Service forwarded to localhost, `frontend_server` session
```

1. **Resolve.** The Flutter SDK comes from the config `roots.flutterSdk`, `FLUTTER_ROOT`, or `flutter` on `PATH`. `flutter pub get` runs unless `--no-pub`. If it fails but `package_config.json` exists, xcross warns `Ignoring flutter pub get error because package_config.json exists.` and continues.
2. **Build.** The same pipeline as [`xcross flutter build`](flutter-build.md), in the chosen mode.
3. **Sign and install.** The first device run asks which App ID to register and saves `bundle_id`. See [App ID on first device run](cli.md#app-id-on-first-device-run) and [Code signing](code-signing.md).
4. **Launch.** CoreDevice starts the app suspended over the RSD tunnel. A minimal gdb-remote client resumes and supervises it, and the Dart VM Service is port-forwarded to localhost. Debug and profile launches pass `--disable-service-origin-check` so the VM Service accepts connections through the tunnel.
5. **Hot reload.** In debug, xcross connects to the VM Service, forwards `print` and `log()` output to your terminal, and prints `Hot reload ready`. See [Hot reload](hot-reload.md).

The keys work immediately. Until hot reload is ready, `r` answers `hot reload is still preparing; wait for "Hot reload ready".`

## Flags

| Flag                                  | Default         |                                                                    |
| ------------------------------------- | --------------- | ------------------------------------------------------------------ |
| `-t, --target`                        | `lib/main.dart` | Entrypoint file.                                                   |
| `--flavor`                            |                 | Custom app flavor, sets `FLUTTER_APP_FLAVOR`.                      |
| `-D, --dart-define`                   |                 | `KEY=VALUE`, repeatable.                                           |
| `--dart-define-from-file`             |                 | `.json` or `.env` file, repeatable.                                |
| `--[no-]pub`                          | on              | Run `flutter pub get` first.                                       |
| `--debug` / `--profile` / `--release` | debug           | Build mode.                                                        |
| `-d, --device-id`                     |                 | Device id or name, flutter-style.                                  |
| `-u, --udid`                          |                 | Device UDID. Wins over `-d`.                                       |
| `--usb` / `--wifi`                    |                 | Search one transport only.                                         |
| `--device-connection`                 | `both`          | `attached`, `wireless` or `both`.                                  |
| `--route`                             |                 | Initial route on launch.                                           |
| `-a, --dart-entrypoint-args`          |                 | Arguments to `main()`, repeatable.                                 |
| `-v, --verbose`                       |                 | Verbose output, including timings and the plugin registration log. |

## Limits

> [!WARNING]
> Your project's `ios/Runner/AppDelegate.swift` and `SceneDelegate.swift` are **not compiled**. xcross builds its own Objective-C `FlutterAppDelegate` runner. Put native setup in a SwiftPM plugin or initialize from Dart. See [Flutter plugins](flutter-plugins.md#limits).

- A wireless session dies when the phone locks or leaves the network. xcross warns `lost the connection to the app on the device` and hot reload is gone for that session. Unlock and run again.
- `run` targets devices only. Profile and release AOT runs work on any device from any host. Simulators are a build target and debug only, as in Flutter itself, see [Build modes and targets](flutter-build.md#build-modes-and-targets).

## Troubleshooting

<details>
<summary>Hot reload could not start over the tunnel</summary>

The message ends with ``Run `xcross tunnel`, then start the app again.`` The tunnel is down or was started before the device reconnected. Restart it in its own terminal:

```sh
xcross tunnel
xcross flutter run
```

</details>

<details>
<summary>Keys do nothing</summary>

xcross reads keys from raw stdin. If it cannot switch the terminal to raw mode it says `could not enable raw stdin — press Enter after 'r'/'R', or check TTY`. Press Enter after the key, or run from a real terminal rather than a piped one.

</details>

<details>
<summary>The app launches to a black screen</summary>

Usually a plugin whose native code was not built, so its first method channel call never returns. Look for a `Plugin "<name>" ...` warning in the build output. See [Flutter plugins](flutter-plugins.md#troubleshooting).

</details>

<details>
<summary>Flutter SDK not configured</summary>

With a declarative config and no SDK set, the build stops with `Flutter SDK not configured. Set roots.flutterSdk ...`. Point `roots.flutterSdk` at your SDK, for example `.fvm/flutter_sdk`. See [Configuration](configuration.md).

</details>

## Related

```cards
refresh | Hot reload internals | DevFS, incremental kernels, keys. | hot-reload.md
package | flutter build | `.app`, `.ipa`, install, precache, clean. | flutter-build.md
wifi | Wireless | Pair once, run with `--wifi`. | wireless.md
code | IDE debugging | F5 and breakpoints through DAP. | ide-integration.md
```
