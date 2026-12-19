---
title: CLI reference
description: Commands, flags and examples for Flutter, DartNative, Compose Multiplatform and Swift or Xcode projects.
---

`xcross <command> [subcommand] [options]`. Add `--help` at any level. `-v` / `--verbose` works everywhere and shows every command and tool line.

> [!IMPORTANT]
> **Coming from 1.x?** In 2.0 `xcross doctor` became `flutter doctor` / `compose doctor`, `xcross clean` became `flutter clean` / `compose clean` / `sdk clean`, and `auth clear` became `auth clean`. Apple ID sign-in uses [remote anisette](authentication.md#remote-anisette) instead of `--adi-library-dir`.

## At a glance

```cards
settings | Machine | `setup` · `sdk install` · `sdk clean` · `auth` · `config` · `cache prune` · `update` · `completion`
wifi | Device | `tunnel` · `install` · `inspect` (`project`, `devices`, `logs`, `crash`)
flutter | Flutter | `flutter run` · `build` · `install` · `precache` · `doctor` · `clean` · `ide`
code | DartNative | `dn doctor` · `dn build` · `dn install` · `dn run`
kotlin | Compose | `compose setup` · `build` · `run` · `doctor` · `clean`
code | Swift & Xcode | `swift new` · `build` · `run` · `install` · `doctor` · `clean`
```

| Command                                      | Does                                                        |
| -------------------------------------------- | ----------------------------------------------------------- |
| `setup`                                      | Install or verify host requirements                         |
| `sdk install <Xcode.xip\|Xcode.app>`         | Extract the Darwin SDK                                      |
| `sdk clean`                                  | Remove the installed Darwin SDK and leftover install copies |
| `auth` / `auth clean`                        | Save or remove Apple credentials                            |
| `config` / `config show` / `config validate` | Edit, print, check [configuration](configuration.md)        |
| `tunnel [--wifi]`                            | Mount the DDI and start the iOS 17+ RSD tunnel                                    |
| `install <ipa\|app>`                         | Sign and install an `.ipa` or `.app` on a connected iPhone                        |
| `inspect <ipa\|app>`                         | Inspect an `.ipa` or `.app` bundle (signing, entitlements, Info.plist, binaries)  |
| `inspect project`                            | Check iOS project settings, push, Firebase, and app version (Flutter, SwiftPM, Xcode) |
| `inspect devices [--watch]`                  | List connected iPhones or watch for connection changes                            |
| `inspect logs [--app <bundle-id>]`           | Stream and filter live iPhone logs over USB                                       |
| `inspect crash list` / `inspect crash pull`  | List or save iPhone crash reports                                                 |
| `flutter run`                                | Build, sign, install, launch, hot reload                    |
| `flutter build`                              | Build a `.app` or `.ipa` (debug, profile, release)          |
| `dn run` | Build, sign, install and launch on a connected iPhone (iOS 17+), with debug hot reload. |
| `dn install` | Build (release by default), sign and install a DartNative app without launching it. |
| `dn build` | Build a DartNative `.app` or `.ipa` with the `dn` SDK. See [dn build](dartnative-build.md). |
| `flutter install`                            | Build (release by default), sign and install, no debugger   |
| `flutter precache`                           | Fetch iOS engine artifacts and AOT compilers ahead of time  |
| `flutter doctor` / `dn doctor` / `compose doctor` / `swift doctor` | Read-only readiness check for that framework        |
| `flutter clean` / `compose clean` / `swift clean` | Clear this project's xcross caches                     |
| `compose setup` / `build` / `run` / `install` | Set up, build, install or run a Compose app                |
| `swift new` / `build` / `run` / `install`    | Create, build, install or run a SwiftPM or Xcode app        |
| `cache prune`                                | Trim unused Flutter engine and compiler caches              |
| `ide vscode` / `ide idea`                    | Wire up IDE debugging (Flutter)                             |
| `update`                                     | Verified self-update                                        |
| `completion`                                 | Print a bash/zsh completion script                          |

## Global options

| Flag              |                                                   |
| ----------------- | ------------------------------------------------- |
| `-v`, `--verbose` | Verbose output (show every command and tool line) |
| `--version`       | Print the xcross version and exit                 |
| `-h`, `--help`    | Usage for any command                             |

Exit codes: `0` success, `64` usage error (bad flag or argument), `1` any other failure. User-facing failures print `error: <message>` without a Dart stack trace.

## setup

```sh
xcross setup
xcross setup --manager winget --yes
```

Reads the [setup manifest](configuration.md#setup) (`setup/managers.yaml` from the release tag, so the first run needs network) and runs this host's script. Before any script runs, xcross prints its name, source URL and SHA-256 and waits for `y`. Swift must already be installed on Linux.

| Flag               |                                                                                                                                                                         |
| ------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `--manager <name>` | Manifest entry to run. Defaults to the one available on this host, asking when there are several (`apt`, `dnf`, `pacman`, `brew`, `winget`, `scoop`, `choco`, `direct`) |
| `-y`, `--yes`      | Run the script and every installer it asks about without confirmation. Required without a terminal                                                                      |
| `--refresh-script` | Refresh the cached remote setup script without executing it                                                                                                             |

<details>
<summary>What setup does on Linux</summary>

- Detects `apt-get`, `dnf` or `pacman`, prompting if several exist.
- Installs `clang`, `lld`, `llvm`, Python, `usbmuxd`, `usbip` and Swift's build dependencies.
- Rejects a `PATH` `ld64.lld` that cannot link for iOS and installs lld 19+ instead.
- Installs `pymobiledevice3` through `pipx`.
- Reports off-`PATH` tool directories back to xcross, which records them under `toolchains`.

</details>

<details>
<summary>What setup does on Windows</summary>

|                | `winget`                                 | `scoop`          | `choco`                      | `direct`         |
| -------------- | ---------------------------------------- | ---------------- | ---------------------------- | ---------------- |
| VS Build Tools | `Microsoft.VisualStudio.2022.BuildTools` | vendor installer | `visualstudio2022buildtools` | vendor installer |
| Swift          | `Swift.Toolchain`                        | `main/swift`     | vendor installer             | vendor installer |
| LLVM           | `LLVM.LLVM`                              | `main/llvm`      | `llvm`                       | GitHub release   |
| Python         | `Python.Python.3.13`                     | `main/python`    | `python313`                  | python.org       |

Vendor installers only run with a valid Microsoft or Apple Authenticode signature. Downloads are checked against the published SHA-256. Pin versions for `direct` with `XCROSS_SWIFT_VERSION`, `XCROSS_LLVM_VERSION`, `XCROSS_PYTHON_VERSION` (see [Environment variables](environment-variables.md)). Chocolatey needs an Administrator PowerShell, Scoop a normal one.

</details>

## sdk

```sh
xcross sdk install <path-to-Xcode.xip|Xcode.app>
xcross sdk clean
```

| Subcommand           |                                                                                                                            |
| -------------------- | -------------------------------------------------------------------------------------------------------------------------- |
| `sdk install <path>` | Extract a host-neutral Darwin Swift SDK, patched against the Swift toolchain currently selected. Replaces any previous SDK |
| `sdk clean`          | Remove the installed SDK plus backup or staging copies an interrupted install left behind                                  |

No flags. Rerun `sdk install` after switching Swift toolchains. See [Darwin SDK](darwin-sdk.md).

## auth

```sh
xcross auth --apple-id you@example.com
xcross auth --issuer-id <uuid> --key-id <id> --private-key AuthKey_ABC123.p8
xcross auth clean
```

| Flag                           |                                                                                                                                                                    |
| ------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `--apple-id <email>`           | Apple ID login. Prompted if omitted                                                                                                                                |
| `--password`                   | Apple ID password. Prompted if omitted                                                                                                                             |
| `--anisette-url <url>`         | Omnisette server for Apple ID login. Default `https://mac-ani.jkcoxson.com`. Also `XCROSS_ANISETTE_URL`                                                            |
| `--issuer-id`                  | App Store Connect API "Issuer ID" (one per team)                                                                                                                   |
| `--key-id`                     | The API key's "Key ID"                                                                                                                                             |
| `--private-key`                | Path to the downloaded `AuthKey_<keyId>.p8`                                                                                                                        |
| `--import-distribution <file>` | Import an Apple Distribution certificate and its unencrypted private key from one PEM (or a certificate with `--distribution-key`), using the saved API key's team |
| `--distribution-key <file>`    | Separate unencrypted PEM key when the certificate file (`.cer` or `.pem`) has none                                                                                 |

`auth clean` takes no options. It deletes the saved key, the Apple ID session and its attestation state, and every certificate, key and profile xcross minted. The old `auth clear` fails with a pointer to it. See [Authentication](authentication.md).

## config

```sh
xcross config            # interactive TUI editor, needs a TTY
xcross config show       # print the path and normalized YAML
xcross config validate   # check every path, non-zero on failure
```

No flags. `validate` also warns when an `environment.PATH` entry shadows the `clang`, `clang++` or `ld64.lld` that `flutter doctor` selects. See [Configuration](configuration.md).

## doctor

```sh
xcross flutter doctor   # in a Flutter project
xcross dn doctor        # in a DartNative project or anywhere to inspect the SDK
xcross compose doctor   # in a Gradle project
xcross swift doctor     # in a SwiftPM or Xcode project
```

Read-only, no flags. Each checks only what its own framework needs: the project, its toolchain, the Darwin SDK, then the shared deployment checks (device tools, auth, connected iOS versions). Output is grouped into project, toolchain and deployment sections, each headed by its worst status. Missing project or device context is a warning. A failed requirement exits non-zero.

`flutter doctor` also reports, for profile and release, whether an AOT compiler is shipped, cached, pinned, published or missing. `compose doctor` lists every Compose requirement on its own row (Kotlin/Native, JDK 21+, Gradle, `swiftc`, `clang`, `ld64.lld`, Swift imports). A missing Kotlin/Native download is only a warning, since the first build fetches it. `swift doctor` discovers `Package.swift`, `*.xcworkspace`, or `*.xcodeproj`, reports scheme/product, deployment target, `xcross_project.yaml` (`swift:` section), unsupported Xcode resources/script phases, and checks Swift imports against the installed Darwin SDK.

## tunnel

```sh
xcross tunnel          # USB
xcross tunnel --wifi   # pair / reconnect wirelessly
```

Mounts the Developer Disk Image and starts the iOS 17+ RSD tunnel. Needs `sudo` on Linux or an Administrator terminal on Windows. Run once per device reconnect.

| Flag     |                                                                                                              |
| -------- | ------------------------------------------------------------------------------------------------------------ |
| `--wifi` | Bootstrap pairing over USB when attached, otherwise reconnect a saved device or advertise pairing on iOS 27+ |

See [Tunnel](tunnel.md) and [Run over Wi-Fi](wireless.md).

## inspect

Read-only inspection of `.ipa`/`.app` bundles, iOS projects, connected devices, live USB logs, and crash reports.

```sh
xcross inspect build/xcross-ios/Runner.ipa --json
xcross inspect project
xcross inspect devices --watch --json
xcross inspect logs --app com.example.app --preset flutter
xcross inspect crash list --app com.example.app
xcross inspect crash pull --latest --app com.example.app --out crash-reports
```

### Bundle inspection

`xcross inspect <ipa|app> [--json] [--normalize]` reports signing identity, provisioning profile, entitlements, `Info.plist`, Mach-O slices, and embedded bundles or extensions inside one `.ipa` file or `.app` directory.

| Flag          |                                                      |
| ------------- | ---------------------------------------------------- |
| `--json`      | Print one JSON document (schema v1)                  |
| `--normalize` | Normalize volatile fields in JSON output (`--json`)  |

### inspect project

`xcross inspect project [--json]` checks the current project's iOS settings, push notification setup, Firebase configuration, and app version. When `pubspec.yaml` is absent and a SwiftPM or Xcode project (`Package.swift`, a `swift:` section in `xcross_project.yaml`, `*.xcworkspace`, or `*.xcodeproj`) is present, it inspects that Swift/Xcode project using the same v1 JSON report schema.

| Flag     |                                      |
| -------- | ------------------------------------ |
| `--json` | Print one JSON object instead of text |

### inspect devices

`xcross inspect devices [--json] [--watch]` lists iPhones connected over USB and Wi-Fi devices with an active RSD tunnel.

| Flag      |                                                                |
| --------- | -------------------------------------------------------------- |
| `--json`  | Write newline-delimited JSON (NDJSON)                          |
| `--watch` | Keep running and report devices on connect/disconnect (Ctrl+C) |

### inspect logs

`xcross inspect logs` streams the iPhone's live syslog over plain USB. Connect the iPhone, unlock it, and tap **Trust**; it does not require `xcross tunnel` or a mounted Developer Disk Image. Output masks device IDs, push tokens, and email addresses by default.

| Flag                  | Default |                                                                                  |
| --------------------- | ------- | -------------------------------------------------------------------------------- |
| `--udid <id>`         |         | Device UDID (when several phones are connected)                                  |
| `--app <bundle-id>`   |         | Filter to this app (bundle id); follows relaunches                               |
| `--process <name>`    |         | Process name or PID (repeatable)                                                 |
| `--grep <regex>`      |         | Case-insensitive regular expression on the message                               |
| `--level <level>`     | `debug` | Minimum level: `debug`, `info`, `notice`, `error`, or `fault`                    |
| `--preset <name>`     |         | `push`, `crash`, or `flutter` (`push` and `crash` require `--app`)               |
| `--save <file>`       |         | Also write the shown lines to this file                                          |
| `--json`              |         | Newline-delimited JSON events on stdout                                          |
| `--duration <seconds>`|         | Stop after this many seconds                                                     |
| `--show-sensitive`    |         | Do not mask UDIDs, push tokens, and email addresses                              |

### inspect crash

Read-only crash report inspection over plain USB (no `xcross tunnel` or Developer Disk Image required). Crash reports can contain device identifiers; review and mask them before sharing.

**`xcross inspect crash list`** lists crash reports on the device, newest first:

| Flag                |                                                  |
| ------------------- | ------------------------------------------------ |
| `--udid <id>`       | Device UDID (when several phones are connected)  |
| `--app <bundle-id>` | Only this app's crashes (bundle id)              |
| `--json`            | Newline-delimited JSON crash events              |

**`xcross inspect crash pull (<name> | --latest)`** saves one crash report to disk and prints its exception summary:

| Flag                | Default         |                                                 |
| ------------------- | --------------- | ----------------------------------------------- |
| `--udid <id>`       |                 | Device UDID (when several phones are connected) |
| `--app <bundle-id>` |                 | Limit `--latest` to this app (bundle id)        |
| `--latest`          |                 | Pull the newest report instead of `<name>`      |
| `--out <dir>`       | `crash-reports` | Output directory for the saved report           |

## Device selection

Shared by `install`, `dn install`, `dn run`, `flutter run`, `flutter install`, `compose run`, `compose install`, `swift run` and `swift install`.

| Flag                  | Default |                                  |
| --------------------- | ------- | -------------------------------- |
| `-d`, `--device-id`   |         | Device id or name                |
| `-u`, `--udid`        |         | Exact UDID, wins over `-d`       |
| `--usb`               |         | Search USB devices only          |
| `--wifi`              |         | Search Wi-Fi devices only        |
| `--device-connection` | `both`  | `attached`, `wireless` or `both` |

Without a selector you get a picker when several devices are connected. `flutter build --sign`, `compose build --sign` and `swift build --sign` accept `-d` / `-u` to pick the device to sign for. There `-u` need not be connected.

## install

```sh
xcross install path/to/App.ipa
xcross install build/Runner.app --no-resign --no-launch
xcross install path/to/App.ipa --ddi ~/DeviceSupport
```

Signs an `.ipa` file or `.app` directory with your saved Apple credentials, installs it on a connected iPhone (iOS 15+), and launches it detached. On iOS 17+, launching goes through CoreDevice; on iOS 15 and 16, xcross mounts a user-supplied Developer Disk Image from `--ddi`, `XCROSS_DDI_DIR`, or `<config>/xcross/DeviceSupport` when present, or prints tap-to-open instructions.

| Flag            | Default |                                                                                                          |
| --------------- | ------- | -------------------------------------------------------------------------------------------------------- |
| `--ddi <dir>`   |         | DeveloperDiskImage folder for iOS 15/16 launch                                                           |
| `--[no-]launch` | on      | Open the app after install                                                                               |
| `--[no-]resign` | on      | Sign with your account before installing. `--no-resign` installs the bundle as it is signed              |
| device flags    |         | `-d`, `-u`, `--usb`, `--wifi`, `--device-connection`. See [Device selection](#device-selection)          |

## SwiftPM backend

For `swift`, `flutter` and `compose`, `build`, `run` and `install` accept `--swift-backend swiftbuild` (default) or `--swift-backend native-legacy` (SwiftPM's `native` backend). The flag overrides the [project setting](swiftpm.md#choose-a-swiftpm-backend) and affects only SwiftPM package builds. Don't use it with `--app`.

## flutter

```sh
xcross flutter run
xcross flutter run -u <UDID> -D API_URL=https://staging.example.com
xcross flutter build --release --ipa --flavor staging -t lib/main_staging.dart
xcross flutter install            # release AOT, no debugger
```

| Flag                           | `run`     | `build`                  | `install` |                                                                                                                                                                                                                       |
| ------------------------------ | --------- | ------------------------ | --------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `-t`, `--target`               | ✓         | ✓                        | ✓         | Entry point (default `lib/main.dart`)                                                                                                                                                                                 |
| `--flavor`                     | ✓         | ✓                        | ✓         | App flavor, sets `FLUTTER_APP_FLAVOR` and picks the flavor's build configuration                                                                                                                                      |
| `-D`, `--dart-define`          | ✓         | ✓                        | ✓         | `KEY=VALUE`, repeatable                                                                                                                                                                                               |
| `--dart-define-from-file`      | ✓         | ✓                        | ✓         | `.json` / `.env`, repeatable                                                                                                                                                                                          |
| `--[no-]pub`                   | ✓         | ✓                        | ✓         | `flutter pub get` first (on)                                                                                                                                                                                          |
| `--debug`                      | ✓ default | ✓ default                | ✓         | Debug build (JIT, hot reload). `install --debug` cannot launch without a debugger                                                                                                                                     |
| `--profile`                    | ✓         | ✓                        | ✓         | Profile build, AOT-compiled for iPhone and iPad from Linux, Windows or macOS. Serves the VM Service for DevTools, no hot reload                                                                                       |
| `--release`                    | ✓         | ✓                        | ✓ default | Release build, AOT-compiled for iPhone and iPad from Linux, Windows or macOS. No hot reload                                                                                                                           |
| `--route`                      | ✓         |                          |           | Initial route                                                                                                                                                                                                         |
| `-a`, `--dart-entrypoint-args` | ✓         |                          |           | Args for `main()`, repeatable                                                                                                                                                                                         |
| `--build-name`                 |           | ✓                        | ✓         | `CFBundleShortVersionString`                                                                                                                                                                                          |
| `--build-number`               |           | ✓                        | ✓         | `CFBundleVersion`                                                                                                                                                                                                     |
| `--[no-]tree-shake-icons`      |           | ✓                        | ✓         | Tree shake icon fonts in profile and release (on)                                                                                                                                                                     |
| `--split-debug-info <dir>`     |           | ✓                        | ✓         | Write Dart debug symbols to a directory (profile, release)                                                                                                                                                            |
| `--obfuscate`                  |           | ✓                        | ✓         | Obfuscate Dart symbols. Requires `--split-debug-info`                                                                                                                                                                 |
| `-i`, `--ipa`                  |           | ✓                        |           | Output `.ipa` instead of `.app`                                                                                                                                                                                       |
| `--target-platform`            |           | ✓                        |           | `iphone` (default, debug, profile and release) or `simulator` (arm64 Simulator app). Simulator builds are debug only, a Flutter engine limit. See [Build modes and targets](flutter-build.md#build-modes-and-targets) |
| `--sign`                       |           | ✓                        |           | Sign with the `xcross auth` account and a development profile for one device: `-u`, else `-d`, else the connected device                                                                                              |
| `--export-method`              |           | ✓                        |           | `development` (default), `app-store` or `ad-hoc`. Distribution implies signing, needs an API key and rejects device selectors. App Store needs `--release`. See [Distribution](distribution.md)                       |
| `--app <path.app>`             |           |                          | ✓         | Install an existing `.app` instead of building                                                                                                                                                                        |
| device flags                   | ✓         | `-d`, `-u` with `--sign` | ✓         | See [Device selection](#device-selection)                                                                                                                                                                             |

Profile and release builds compile Dart ahead of time into native `App.framework` code on every host, the same way `flutter build ios --release` does on a Mac. See [Build modes and targets](flutter-build.md#build-modes-and-targets).

`flutter build` output is unsigned unless `--sign` or a distribution `--export-method` is given. Development profiles cover the team's registered devices, while `--export-method app-store` is for TestFlight and the App Store. `flutter install` over USB installs through `usbmuxd` and needs no `xcross tunnel`. See [Flutter run](flutter-run.md) and [Flutter build](flutter-build.md).

### Other flutter subcommands

| Subcommand         | Flags                                                 |                                                                                                              |
| ------------------ | ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------ |
| `flutter precache` | `--mode debug\|profile\|release\|all` (default `all`) | Download iOS engine artifacts and, for profile and release, the iOS AOT compiler for the current Flutter SDK |
| `flutter doctor`   | none                                                  | Read-only check of project, toolchain, Darwin SDK, auth and devices                                          |
| `flutter clean`    | none                                                  | Clear this project's native asset, asset catalog and SwiftPM caches (device and simulator)                   |
| `flutter dap`      | hidden                                                | Debug Adapter Protocol server, spawned by your IDE                                                           |

### App ID on first device run

The first device build of an app asks which App ID to register, and saves the answer so it can be committed:

```matrix
Choice | App ID | Good for
Prefixed (default) | `XCR-<TEAM>.com.example.app` | never collides with another team
Original | `com.example.app` | Sign in with Apple, push, passkeys, associated domains
```

```yaml
# pubspec.yaml (Compose: xcross_project.yaml)
xcross:
  bundle_id: original # or prefixed
```

Precedence: `XCROSS_BUNDLE_ID=original|prefixed` for one run, then the saved `bundle_id`, then an App ID the team already has, then the question. CI and IDE sessions can't be asked: they use the saved value, else fall back to prefixed. See [Bundle identity](bundle-identity.md).

## dn

```text
xcross dn doctor
xcross dn run [--debug|--profile|--release] [-d <device> | -u <UDID>] [--usb|--wifi]
xcross dn install [--app <path.app> | --release | --profile | --debug] [-d <device> | -u <UDID>] [--usb|--wifi]
xcross dn build [--target-platform simulator|iphone] [--release|--profile|--debug] [--ipa] [--sign] [--no-pub]
```

[Set up DartNative](dartnative.md) before building. Run `xcross dn <command> --help` to see all flags for a command.

| Command | Default | When to use it |
| --- | --- | --- |
| [dn doctor](dartnative-doctor.md) | Read-only checks | Diagnose missing SDK files, dependencies or signing credentials. |
| [dn build](dartnative-build.md) | Unsigned debug `.app` for iPhone | Create an app or use `--release --ipa` to package it. |
| [dn run](dartnative-run.md) | Debug with hot reload | Launch on an iPhone with `xcross tunnel` running. |
| [dn install](dartnative-install.md) | Release, no launch | Install from source or pass an existing device `.app` with `--app`. |

For personal apps, see [when to pass a DartNative license file](dartnative-build.md#licensing-and-device-builds). This is separate from Apple code signing.

## compose

```sh
xcross compose setup
xcross compose build --ipa --configuration release
xcross compose run --watch
```

### compose setup

| Flag              |                                                 |
| ----------------- | ----------------------------------------------- |
| `--check`         | Check prerequisites without installing anything |
| `--force`         | Refresh the Kotlin/Native cache atomically      |
| `-v`, `--verbose` | Full toolchain download and warm-up output      |

### compose build

| Flag                   | Default                              |                                                                                                                                                                           |
| ---------------------- | ------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `--configuration`      | `debug`                              | `debug` or `release`                                                                                                                                                      |
| `--bundle-id`          |                                      | Override `CFBundleIdentifier`                                                                                                                                             |
| `--app-name`           |                                      | Override the iOS product name                                                                                                                                             |
| `--ipa`                |                                      | Output `.ipa` instead of `.app`                                                                                                                                           |
| `--framework`          |                                      | Build only the Kotlin/Native framework                                                                                                                                    |
| `--entry`              | `auto`                               | `auto` (SwiftUI `@main` host when present, else the Kotlin `ComposeUIViewController`), `swift` or `kotlin`                                                                |
| `--ios-app-dir <path>` | `ios_app_dir` setting, then `iosApp` | The iOS app folder, relative to the project root                                                                                                                          |
| `--target-platform`    | `iphone`                             | `iphone` or `simulator` (outputs `.app` to `build/xcross-ios-simulator/` across Windows, Linux and macOS)                                                             |
| `--sign`               |                                      | Sign for one device, like `flutter build --sign`                                                                                                                          |
| `--export-method`      | `development`                        | `app-store` or `ad-hoc` signs with a distribution identity. App Store needs `--configuration release`. Cannot combine distribution with `--framework` or device selectors |
| `-d`, `-u`             |                                      | Device to sign for (with `--sign`)                                                                                                                                        |
| `-v`, `--verbose`      |                                      | Full Gradle, Kotlin/Native and linker output                                                                                                                              |

### compose run

| Flag                   | Default |                                                                         |
| ---------------------- | ------- | ----------------------------------------------------------------------- |
| device flags           |         | See [Device selection](#device-selection)                               |
| `--bundle-id`          |         | Override `CFBundleIdentifier`. An App ID your team owns is signed as-is |
| `-a`, `--app-argument` |         | Args for `main()`, repeatable                                           |
| `--entry`              | `auto`  | As in `build`                                                           |
| `--ios-app-dir <path>` |         | As in `build`                                                           |
| `--watch`              |         | Rebuild, reinstall and relaunch on `r`. A fast restart, not hot reload  |
| `-v`, `--verbose`      |         | Verbose output                                                          |

`compose run` always builds the `debug` configuration. For a release build, use `compose build --configuration release`. Both configurations are compiled ahead of time to native code by Kotlin/Native. Simulator builds (`compose build --target-platform simulator`) produce an `.app` bundle on Windows, Linux and macOS (launching the Simulator itself requires macOS).

`compose doctor` and `compose clean` take no flags. See [Compose Multiplatform](compose.md).

## swift

Build, install, run and scaffold native Xcode (`.xcodeproj` / `.xcworkspace` + `.xcscheme`) and SwiftPM (`Package.swift` + optional `xcross_project.yaml`) iOS apps without Xcode. See [Swift and Xcode apps](swift.md).

```sh
xcross swift new MyApp --org-id com.acme
xcross swift build --configuration release --ipa --sign -u <UDID>
xcross swift install
xcross swift run --watch
```

### swift new

`xcross swift new <name>` generates a SwiftUI SwiftPM project (`Package.swift`, `xcross_project.yaml`, `Sources/`, `.gitignore`, `.sourcekit-lsp/config.json`).

| Flag                | Default       |                                                                                                      |
| ------------------- | ------------- | ---------------------------------------------------------------------------------------------------- |
| `--org-id <id>`     | `com.example` | Organization prefix used for `swift.org_id` in `xcross_project.yaml` (`<org_id>.<module>`)           |
| `--bundle-id <id>`  |               | Explicit `swift.bundle_id` in `xcross_project.yaml` instead of `swift.org_id`                        |
| `--executable`      | off           | Generate an `.executable` product and `.executableTarget` instead of `.library` + `.target`          |
| `--skip-lsp`        | off           | Skip `.sourcekit-lsp/config.json` and write `swift.skip_lsp: true` in `xcross_project.yaml`          |
| `--force`           | off           | Overwrite files in a non-empty target directory                                              |
| `--directory <dir>` | current dir   | Parent directory where `<name>` is created                                                   |

### swift build

| Flag                | Default     |                                                                                                                                                                            |
| ------------------- | ----------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `--configuration`   | `debug`     | `debug` or `release`                                                                                                                                                       |
| `--project <path>`  | auto        | Explicit `.xcworkspace`, `.xcodeproj`, `Package.swift` / `Package@swift-*.swift`, or directory containing `Package.swift`                                                 |
| `--scheme <name>`   |             | Xcode `.xcscheme` name (rejected on SwiftPM projects)                                                                                                                      |
| `--product <name>`  |             | SwiftPM product or Xcode target/product name                                                                                                                               |
| `--bundle-id`       |             | Override `CFBundleIdentifier`                                                                                                                                              |
| `--app-name`        |             | Override the iOS product name                                                                                                                                              |
| `--ipa`             | off         | Package an `.ipa` instead of `.app` (rejected for simulator)                                                                                                               |
| `--sign`            | off         | Sign with `xcross auth` credentials and a development profile (`iphone` only)                                                                                              |
| `-d`, `--device-id` |             | Device id or name to sign for (with `--sign`)                                                                                                                              |
| `-u`, `--udid`      |             | Device UDID to sign for (with `--sign`; wins over `-d`)                                                                                                                    |
| `--export-method`   | `development` | `development`, `app-store` (needs `--configuration release`), or `ad-hoc`. Distribution implies signing (`iphone` only; rejects device selectors). Pass `--ipa` to package a `.ipa` instead of a `.app` |
| `--target-platform` | `iphone`    | `iphone` (outputs to `build/xcross-ios/`) or `simulator` (outputs to `build/xcross-ios/simulator/` natively on Windows, Linux and macOS)                                   |
| `-v`, `--verbose`   | off         | Full compiler and linker output                                                                                                                                            |

### swift run

| Flag                   | Default |                                                                                     |
| ---------------------- | ------- | ----------------------------------------------------------------------------------- |
| device flags           |         | See [Device selection](#device-selection)                                           |
| `--configuration`      | `debug` | `debug` or `release`                                                                |
| `--project <path>`     | auto    | Explicit `.xcworkspace`, `.xcodeproj`, `Package.swift`, or directory                |
| `--scheme <name>`      |         | Xcode `.xcscheme` name                                                              |
| `--product <name>`     |         | SwiftPM product or Xcode target/product name                                        |
| `--bundle-id`          |         | Override `CFBundleIdentifier`                                                       |
| `--app-name`           |         | Override the iOS product name                                                       |
| `-a`, `--app-argument` |         | Argument passed to the app, repeatable                                              |
| `-w`, `--watch`        | off     | Watch sources by content hash and rebuild, reinstall and relaunch on `r` (`q` quits)|
| `-v`, `--verbose`      | off     | Verbose output                                                                      |

### swift install

| Flag               | Default   |                                                                                                         |
| ------------------ | --------- | ------------------------------------------------------------------------------------------------------- |
| `--app <path.app>` |           | Install an existing `.app` bundle instead of building. Rejects `--configuration`, `--project`, `--scheme`, `--product`, `--bundle-id`, `--app-name` and `--swift-backend` when set |
| `--configuration`  | `release` | `debug` or `release`                                                                                    |
| `--project <path>` | auto      | Explicit `.xcworkspace`, `.xcodeproj`, `Package.swift`, or directory                                    |
| `--scheme <name>`  |           | Xcode `.xcscheme` name                                                                                  |
| `--product <name>` |           | SwiftPM product or Xcode target/product name                                                            |
| `--bundle-id`      |           | Override `CFBundleIdentifier`                                                                           |
| `--app-name`       |           | Override the iOS product name                                                                           |
| device flags       |           | See [Device selection](#device-selection)                                                               |
| `-v`, `--verbose`  | off       | Verbose output                                                                                          |

`swift doctor` (read-only) and `swift clean` (clears `build/xcross-ios` and `build/xcross-ios-simulator`) take no flags.

## upload

```sh
xcross upload build/xcross-ios/Runner.ipa
```

Takes exactly one path to an `.ipa` file (not a directory). Sends an App Store-signed IPA to App Store Connect and wait for processing, using the saved API key. The app record must already exist. See [Distribution](distribution.md).

| Flag                  | Default             |                                                       |
| --------------------- | ------------------- | ----------------------------------------------------- |
| `--app-id <id>`       | lookup by bundle id | App Store Connect app id (letters and digits only)    |
| `--[no-]wait`         | on                  | Wait for Apple's processing verdict                   |
| `--timeout <minutes>` | `30`                | Processing timeout, a positive number                 |
| `--dry-run`           | off                 | Inspect the IPA and look up the app without uploading |

## cache

```sh
xcross cache prune --dry-run
xcross cache prune --older-than 14
```

| Flag                  | Default |                                                                                                 |
| --------------------- | ------- | ----------------------------------------------------------------------------------------------- |
| `--dry-run`           |         | List what would be removed                                                                      |
| `--older-than <days>` | `30`    | Only remove entries unused this long. Entries for a Flutter SDK xcross can find are always kept |

See [Caching](caching.md).

## ide

```sh
xcross ide vscode   # upsert .vscode/* for Run & Debug and Hot Reload
xcross ide idea     # JetBrains DAP run configuration (needs LSP4IJ)
```

No flags. See [IDE integration](ide-integration.md).

## update

```sh
xcross update
xcross update --check
xcross update --ref main
```

| Flag          |                                                                |
| ------------- | -------------------------------------------------------------- |
| `--check`     | Report the target version or resolved ref without installing   |
| `--ref <ref>` | Install a release tag, branch, or full 40-character commit SHA |
| `--force`     | Reinstall even if current                                      |
| `-y`, `--yes` | Skip the confirmation                                          |

See [Updates](updates.md).

## clean

```sh
xcross flutter clean   # this project's native asset + SwiftPM caches (device and simulator)
xcross compose clean   # this project's xcross build output + Kotlin/Native caches
xcross swift clean     # this project's xcross Swift/Xcode build output (device and simulator)
xcross sdk clean       # the installed Darwin SDK
xcross auth clean      # credentials and signing material
```

Shared caches and unrelated build output are left alone. For shared Flutter caches use `cache prune`.

## completion

```sh
xcross completion >> ~/.zshrc   # or ~/.bashrc
```

See [Shell completion](shell-completion.md).

## Environment

The common ones. The full list is in [Environment variables](environment-variables.md).

| Variable                   |                                                                                      |
| -------------------------- | ------------------------------------------------------------------------------------ |
| `XCROSS_OFFLINE=1`         | Skip Apple and sign from the cache. See [offline](authentication.md#working-offline) |
| `XCROSS_BUNDLE_ID`         | `original` or `prefixed` for this run                                                |
| `XCROSS_APP_GROUP`         | App Group to use with an API key                                                     |
| `XCROSS_ANISETTE_URL`      | Omnisette server for Apple ID login                                                  |
| `XCROSS_CONFIG`            | Path to a [config file](configuration.md)                                            |
| `XCROSS_CACHE_DIR`         | Root for the AOT compiler and SwiftPM caches                                         |
| `XCROSS_NO_UPDATE_CHECK=1` | Silence the new-release hint                                                         |
