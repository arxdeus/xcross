---
title: Build and run Compose apps
description: Use xcross compose setup, build, run, doctor and clean, and iterate fast with the --watch restart loop.
label: Build and run
---

Five subcommands cover the whole Compose loop on Windows and Linux. `compose run --watch` keeps the device session open and restarts the app in seconds when nothing Kotlin changed.

```flow
wrench | setup | Kotlin/Native once
check | doctor | readiness
package | build | `.app`, `.ipa`, `.framework`
play | run | install + launch
refresh | --watch | `r` to restart
```

## Commands

```cards
download | compose setup | Install or check the Kotlin/Native toolchain. | kotlin-native.md
check | compose doctor | Read-only check of the project and every tool the build needs.
package | compose build | Build a `.app`, `.ipa` or `.framework` without Xcode.
play | compose run | Build, install and launch on a device, optionally in a watch loop.
archive | compose clean | Delete this project's xcross build output and Kotlin/Native caches.
```

## Build

```sh tab="Device app"
xcross compose build
```

```sh tab="Signed .ipa"
xcross compose build --ipa --sign -d "My iPhone"
```

```sh tab="Release"
xcross compose build --configuration release
```

```sh tab="Framework only"
xcross compose build --framework
```

```sh tab="Simulator"
xcross compose build --target-platform simulator
```

Each build runs these steps. Swift packages are built before the Kotlin compile so a missing Swift import fails early.

```flow vertical
wrench | Resolving toolchain | JDK, Gradle, Kotlin/Native, swiftc, clang, Darwin SDK, ld64.lld
package | Building Swift packages | only for a SwiftUI host with packages
kotlin | Compiling Kotlin sources | Gradle `:<module>:dumpIosDeps` → module klib + dependency list
layers | Building `<Name>.framework` | `konanc`, skipped when inputs are unchanged
cpu | Compiling Runner | SwiftUI host or generated Objective-C runner
smartphone | Assembling `<App>.app` | resources, Info.plist, entitlements, signing
```

Without `--sign`, the output is unsigned: `Wrote unsigned <path> (use --sign, xcross compose run, or an external re-signer)`. With `--sign`, xcross uses the account saved by `xcross auth` and a development profile for one device: `--udid`, else `--device-id`, else the connected device. `--udid` works for a device that is not connected.

### compose build flags

| Flag                | Default                      |                                                                                                                                        |
| ------------------- | ---------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| `--configuration`   | `debug`                      | `debug` or `release`. Both produce AOT-compiled native code. Release adds `-opt` (optimized) and skips the debug-only compiler caches. |
| `--bundle-id`       | from the Xcode project       | Override `CFBundleIdentifier`.                                                                                                         |
| `--app-name`        | from the Xcode project       | Override the iOS product name.                                                                                                         |
| `--ipa`             | off                          | Output a `.ipa` instead of a `.app` when the project produces an app.                                                                  |
| `--framework`       | off                          | Build only the Kotlin/Native framework, whatever entry the project has.                                                                |
| `--sign`            | off                          | Sign for one device. iPhone builds only, not with `--framework`.                                                                       |
| `-d`, `--device-id` |                              | Connected device id or name to sign for (with `--sign`).                                                                               |
| `-u`, `--udid`      |                              | Device UDID to sign for. Wins if both selectors are set.                                                                               |
| `--entry`           | `auto`                       | `auto`, `swift` or `kotlin`. See [entry points](compose-project.md#choosing-the-entry-point).                                          |
| `--ios-app-dir`     | `ios_app_dir`, then `iosApp` | The iOS app folder. See [the iOS app folder](compose-project.md#the-ios-app-folder).                                                   |
| `--target-platform` | `iphone`                     | `iphone` or `simulator`. Simulator builds need a macOS host (`Compose iOS simulator builds are supported only on macOS.`).             |
| `-v`, `--verbose`   | off                          | Full Gradle, Kotlin/Native and linker output.                                                                                          |

## Run

`compose run` needs a device reachable through `xcross tunnel`. Physical-device launch requires iOS 17 or later.

```steps
Start the tunnel | xcross tunnel | Keep it running in another terminal. See [Tunnel](tunnel.md).
Run | xcross compose run -d "My iPhone" | First run asks for the App ID form and saves it.
Iterate | xcross compose run --watch | Press `r` after edits, `q` to quit.
```

| Flag                   | Default                      |                                                                                                  |
| ---------------------- | ---------------------------- | ------------------------------------------------------------------------------------------------ |
| `-d`, `--device-id`    |                              | Target device id or name (flutter-style).                                                        |
| `-u`, `--udid`         |                              | Target device UDID.                                                                              |
| `--usb` / `--wifi`     |                              | Search USB or Wi-Fi devices only.                                                                |
| `--device-connection`  | `both`                       | `attached`, `wireless` or `both`.                                                                |
| `--bundle-id`          | from the Xcode project       | An App ID your team already owns is signed as-is, keeping Sign in with Apple, passkeys and push. |
| `-a`, `--app-argument` |                              | Argument passed to the app, repeatable.                                                          |
| `--entry`              | `auto`                       | `auto`, `swift` or `kotlin`.                                                                     |
| `--ios-app-dir`        | `ios_app_dir`, then `iosApp` | The iOS app folder.                                                                              |
| `--watch`              | off                          | Rebuild, reinstall and relaunch on `r`.                                                          |
| `-v`, `--verbose`      | off                          | Verbose output.                                                                                  |

`compose run` always builds the `debug` configuration (still AOT native code, with compiler caches for fast rebuilds). For an optimized app, use `xcross compose build --configuration release --ipa --sign`.

> [!NOTE]
> A framework-only project has nothing to launch. `compose run` and `--ipa` need a SwiftUI host or a Kotlin `ComposeUIViewController` entry.

## The watch loop

Kotlin/Native compiles the app ahead of time into a Mach-O binary. JetBrains' Compose Hot Reload needs a JVM target and JetBrains Runtime class redefinition, neither of which exists on a device. So `--watch` is a **fast restart**: rebuild, reinstall and relaunch, while the terminal session, device selection and RSD tunnel stay warm.

```keys
r | Rebuild if a watched file changed, then reinstall and relaunch
q | Quit the session
```

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross compose run --watch</div>

```text
No source changes - app left running
Changed 2 files - rebuilding
```

</div>

### What counts as a change

Files are compared by content hash, not mtime. Mtime is unreliable on virtiofs and WSL mounts and across the Gradle daemon's own writes, and a false "changed" costs a full Kotlin/Native rebuild.

| Watched                               |                                                                                                           |
| ------------------------------------- | --------------------------------------------------------------------------------------------------------- |
| `.kt`, `.kts`                         | Kotlin sources and Gradle scripts. A dependency bump changes the framework without touching a `.kt` file. |
| `.klib`, `.toml`, `.properties`       | Libraries, version catalogs, Gradle properties.                                                           |
| SwiftUI host `.swift` files           | Only those the host build compiles.                                                                       |
| `project.pbxproj`, `Package.resolved` | The host's Swift packages.                                                                                |

Skipped folders: `build`, `.gradle`, `.git`, `.idea`, `.kotlin`, `DerivedData`.

A failed rebuild prints `Rebuild failed: ...` and keeps the current app running, so a typo never tears down a working session.

### Why it is fast

The `konanc` step dominates: about 133 s of a 147 s cycle on the Compose sample. xcross stamps every framework build with a digest of the module klib, every dependency klib and the exact compiler arguments. When the stamp matches, `konanc` is skipped.

```flow
refresh | Full rebuild | ~145 s
zap | Stamp hit | ~12 s
```

The stamp is removed before each compile, so an interrupted build never claims success. Debug builds also reuse per-library compiler caches. See [Kotlin/Native caches](kotlin-native.md#compiler-caches).

## Debugging

Compose launches use native attached debugging to supervise the process and stream its output after install. There is no Kotlin source-level DAP yet, so IDE breakpoints are Flutter-only. Use `-v` for the full Gradle, Kotlin/Native and linker output when a build fails.

## Doctor

`xcross compose doctor` is read-only. It shows two sections.

```matrix
Row | Checks
`Project` | the chosen KMP module, or why detection failed
`iOS app` | the iOS app folder, relative to the project root
`Swift imports` | host imports against the Darwin SDK and Swift packages
`Kotlin/Native` | installed, or a warning: the first build downloads it
`JDK 21+` | a matching JDK
`Gradle` | the wrapper or `gradle` on PATH
`swiftc`, `clang`, `ld64.lld` | the native toolchain
`Darwin SDK` | the installed iOS SDK
```

## Clean

```sh
xcross compose clean
```

Deletes the project-local folders xcross owns, for device and simulator targets:

```text
build/xcross-ios/            # framework copy, .app, konanc args, toolchain config, caches
build/xcross-ios-simulator/  # the same set plus its runners
build/xcross-compose/        # Swift runner, generated-runner sources, Swift module cache
iosApp/.build/runner/        # Objective-C runner objects
```

With nothing to delete it prints `No xcross Compose build caches found`. The shared Kotlin/Native distribution under `~/.konan` is not touched. Use `xcross compose setup --force` to refresh it.

## Troubleshooting

<details>
<summary>--sign applies to iphone builds only</summary>

Simulator builds are not signed with a device profile. Drop `--sign`, or build with `--target-platform iphone`.

</details>

<details>
<summary>--sign needs an app, but this project built a framework</summary>

The project has no runnable entry. Add a SwiftUI `@main` host or a Kotlin `ComposeUIViewController` entry, or check `--entry` and `--ios-app-dir`. See [Project detection](compose-project.md).

</details>

<details>
<summary>Pressing r does nothing</summary>

No watched file changed, so the app is left running. Files under `build/` or in other extensions are not watched. Change a `.kt` file or restart `compose run`.

</details>

<details>
<summary>Gradle fails with Permission denied on gradlew</summary>

A `gradlew` committed from Windows without the executable bit is run through `sh` on macOS and Linux. Update xcross if you still see this. Doctor's `Gradle` row shows which Gradle is used.

</details>

<details>
<summary>A build runs out of memory</summary>

Debug builds compile each dependency into its own cache to keep clang small. Lower parallelism with `XCROSS_KONAN_CACHE_JOBS=1`. See [Kotlin/Native](kotlin-native.md#compiler-caches).

</details>

## Related

```cards
settings | Project detection | Modules, entries, iOS app folder. | compose-project.md
code | SwiftUI host | Swift sources, imports and packages. | compose-swiftui.md
cpu | Kotlin/Native | Toolchain, caches, JDK. | kotlin-native.md
wifi | Tunnel | Keep the device reachable. | tunnel.md
smartphone | Devices | Pick the target device. | devices.md
help | CLI reference | Every command. | cli.md#compose
```
