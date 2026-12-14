---
title: flutter build
description: Produce a Flutter iOS .app or .ipa in debug, profile or release on any host, install it as a standalone app, and manage the engine and build caches.
---

`xcross flutter build` turns a Flutter project into an iOS `.app` or `.ipa` without Xcode. `xcross flutter install` puts a standalone build on a phone. `precache` and `clean` manage what those builds download and keep.

```cards
package | build | Debug, profile or release `.app`, optionally an `.ipa`. Unsigned unless `--sign` or a distribution `--export-method`. | #build
download | install | Build (release by default), sign and install a standalone app. | #install
archive | precache | Fetch engine artifacts and AOT compilers ahead of time. | #precache
refresh | clean | Drop the project's native asset and SwiftPM caches. | #clean
```

## build

```sh tab="Debug .app"
xcross flutter build
```

```sh tab="Release .ipa"
xcross flutter build --release --ipa
```

```sh tab="Signed for a device"
xcross flutter build --release --ipa --sign -u 00008110-001A2B3C4D5E6F70
```

```sh tab="Simulator"
xcross flutter build --target-platform simulator
```

```sh tab="Obfuscated"
xcross flutter build --release --split-debug-info build/symbols --obfuscate
```

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross flutter build --release --ipa</div>

```text
✓ Resolving dependencies
✓ Building App.framework
✓ Building native assets
✓ Building Flutter plugins (Swift Package Manager)
✓ Compiling Runner
✓ Wrote unsigned build/xcross-ios/my_app.ipa (use --sign, xcross flutter run, or an external re-signer)
```

</div>

### Outputs

| Target                                       | Path                                   |
| -------------------------------------------- | -------------------------------------- |
| Device (`--target-platform iphone`, default) | `build/xcross-ios/<app>.app`           |
| Simulator (`--target-platform simulator`)    | `build/xcross-ios-simulator/<app>.app` |
| With `--ipa`                                 | `<app>.ipa` next to the `.app`         |
| Profile and release                          | dSYMs next to the `.app`               |

`<app>` is the `name:` from `pubspec.yaml`. The previous bundle is deleted before each build.

The `.ipa` is packaged in pure Dart as `Payload/<app>.app`, zipped. Symlinks are dereferenced (codesign rejects interior symlinks) and Mach-O files keep their executable bit even when built on Windows, where `stat` has no exec bit.

### Signing

A plain `build` writes an **unsigned** bundle. This differs from Flutter on a Mac, where Xcode signs with the project's signing settings and `flutter build ipa` exports for the App Store by default. xcross ignores the Xcode signing settings. See [How this differs from Flutter on a Mac](distribution.md#how-this-differs-from-flutter-on-a-mac). For TestFlight use `xcross flutter build --release --ipa --export-method app-store`, then `xcross upload <ipa>`. See [Distribution](distribution.md). For development, sign during the build or install:

```cards
key | --sign | Sign now with your `xcross auth` account and a development profile for the team's registered devices. | code-signing.md
play | flutter run | Signs during install, see [flutter run](flutter-run.md).
wrench | External re-signer | Hand the unsigned `.ipa` to your own pipeline.
```

`--sign` picks the device by `-u/--udid` (need not be connected), else `-d/--device-id`, else the connected device. Rules enforced by the CLI:

- `--device-id and --udid require --sign.`
- `--sign applies to iphone builds only.`

## Build modes and targets

xcross builds Flutter iOS apps in all three Flutter modes. On a **device** (`--target-platform iphone`, the default), debug runs JIT and profile and release are ahead-of-time (AOT) compiled to machine code, from Linux, Windows and macOS hosts alike (x64 and arm64, since xcross 2.0.3). The **simulator** target is debug only, exactly as with `flutter build ios` on a Mac.

```matrix
Target | Debug (default) | Profile | Release
Device, Linux host | JIT | AOT | AOT
Device, Windows host | JIT | AOT | AOT
Device, macOS host | JIT | AOT | AOT
Simulator, any host | JIT | not supported (Flutter) | not supported (Flutter)
```

```matrix
 | Debug (default) | Profile | Release
Dart code | JIT kernel in `kernel_blob.bin` | AOT `App.framework/App` | AOT `App.framework/App`
Hot reload via `run` | yes | no | no
VM Service, DevTools | yes | yes | no
`--tree-shake-icons` | ignored | on by default | on by default
`--split-debug-info`, `--obfuscate` | rejected | yes | yes
dSYM | no | yes | yes
```

`xcross flutter build --release`, `xcross flutter run --profile` or `--release`, and `xcross flutter install` (release by default) all produce AOT apps. The compiler comes from the Flutter engine on macOS and from a verified `xcross_gen_snapshot` download on Linux and Windows, see [The AOT compiler](#the-aot-compiler).

**Why the simulator is debug only.** This is a Flutter engine limit, not an xcross one. In the `ios-profile` and `ios-release` engine artifacts, only the device slice of `Flutter.xcframework` is an AOT runtime. The `ios-arm64_x86_64-simulator` slice is a JIT runtime in every mode, so it cannot run an AOT snapshot. Flutter's own `flutter build ios --simulator --release` stops with `Release mode is not supported for simulators.` xcross mirrors that check: profile and release simulator builds fail with `Profile mode is not supported for simulators. Build for a device or use --debug.` (or `Release mode ...`).

`--obfuscate` without `--split-debug-info` fails with `--obfuscate can only be used in combination with --split-debug-info.`

### Versions

`--build-name` sets `CFBundleShortVersionString` and `--build-number` sets `CFBundleVersion`. Without them xcross reads `version:` from `pubspec.yaml` (`1.2.3+45`), and warns when that value is not a valid version. The same values become the `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER` defines.

### Flags

| Flag                                  | Default         |                                                                                |
| ------------------------------------- | --------------- | ------------------------------------------------------------------------------ |
| `-t, --target`                        | `lib/main.dart` | Entrypoint file.                                                               |
| `--flavor`                            |                 | Flavor build configuration, sets `FLUTTER_APP_FLAVOR`.                         |
| `-D, --dart-define`                   |                 | `KEY=VALUE`, repeatable.                                                       |
| `--dart-define-from-file`             |                 | `.json` or `.env`, repeatable.                                                 |
| `--[no-]pub`                          | on              | Run `flutter pub get` first.                                                   |
| `--target-platform`                   | `iphone`        | `iphone` or `simulator`.                                                       |
| `--debug` / `--profile` / `--release` | debug           | Build mode, only one. See [Build modes and targets](#build-modes-and-targets). |
| `--build-name`                        | from pubspec    | `CFBundleShortVersionString`.                                                  |
| `--build-number`                      | from pubspec    | `CFBundleVersion`.                                                             |
| `--[no-]tree-shake-icons`             | on              | Keep only used icon glyphs. Profile and release.                               |
| `--split-debug-info`                  |                 | Write Dart debug symbols to this directory.                                    |
| `--obfuscate`                         |                 | Obfuscate Dart symbols. Needs `--split-debug-info`.                            |
| `-i, --ipa`                           |                 | Output a `.ipa` instead of a `.app`.                                           |
| `--sign`                              |                 | Sign with your `xcross auth` account.                                          |
| `-d, --device-id`                     |                 | Device to sign for, with `--sign`.                                             |
| `-u, --udid`                          |                 | UDID to sign for, with `--sign`. Wins over `-d`.                               |

## How a build works

xcross does not wrap `flutter build ios`, which refuses to run off macOS. It reimplements the device build with the same engine artifacts and compilers.

```flow vertical
settings | Resolve | SDK, `pub get`, bundle id, versions, deployment target
code | Compile Dart | `frontend_server` kernel, or AOT via `gen_snapshot`
layers | Assets | `flutter_assets`, fonts, shaders via `impellerc`, licenses
cpu | Native | native-asset hooks, statically linked plugins, Runner via clang and ld64.lld
package | Assemble | Flutter.framework, App.framework, Info.plist, Assets.car, `.app`
```

```steps
Resolving dependencies | | `flutter pub get`, skipped with `--no-pub`.
Building App.framework | | Kernel, assets and, for AOT, `gen_snapshot`. Intermediates live in `build/.../xcross-flutter-<mode>`.
Building native assets | | Dart build hooks through Flutter's native-assets target with Apple tool shims. Output is thinned to arm64 and recorded in `NativeAssetsManifest.json`.
Building Flutter plugins (Swift Package Manager) | | Runner links the plugin aggregate statically. See [Flutter plugins](flutter-plugins.md).
Compiling Runner | | xcross compiles the project's Runner sources and links the generated plugin library. Set `XCROSS_RUNNER=shim` to use the generic Objective-C runner instead.
Assemble | | Info.plist, icons, launch screen, entitlements, app extensions, then the `.app`.
```

### Asset transformers

xcross runs the `transformers` declared on Flutter assets and shaders, including those from dependencies. Each selected file and resolution variant goes through the listed packages in order. The bundle keeps the original asset key. For shaders, `impellerc` compiles the transformed source.

Make sure each transformer package is available to `dart run` from the app root. xcross uses the selected Flutter SDK's Dart executable, forwards each step's `args` and sets `FLUTTER_BUILD_MODE` to `debug`, `profile` or `release`. If a step exits unsuccessfully or produces no output file, the build stops and reports the package, asset and tool output.

<details>
<summary>Engine artifacts and the Flutter SDK</summary>

`IosEngineCache` reads the engine revision your Flutter SDK pins and downloads what Flutter's tool would cache: `Flutter.xcframework`, the debug VM and isolate snapshots, the host `frontend_server`, and the patched Dart SDK. The app runs on the identical engine binary an Xcode build embeds.

On Linux and Windows, iOS artifacts already in the SDK are reused only when the framework's engine revision matches the SDK engine. Mismatched ones are fetched into the xcross cache instead, so a stale `Flutter.framework` can no longer reject the kernel with `Invalid SDK hash`.

flutter_tools runs inside an xcross-owned workspace that reads the Flutter SDK and engine artifacts without writing to them. A partial, stale or written-through workspace is rebuilt rather than reused. Read-only Flutter SDKs work.

**Windows paths with spaces.** If `Building native assets` fails at `dart compile kernel` with a truncated path such as `'C:\Users\Example' is not recognized`, use Flutter **3.50.0 or later**. Flutter 3.47.x bundles a hook runner that invokes Dart through `cmd.exe`, which can strip the quotes around the cached Dart executable. Flutter 3.50.0 includes the [upstream fix](https://github.com/dart-lang/native/pull/3466). Select the updated SDK in xcross and rerun the build or install. You do not need to move the cache or use an 8.3 profile name.

</details>

<details>
<summary>Debug builds: kernel in App.framework</summary>

The Dart VM in a debug app runs kernel bytecode. `frontend_server` (against the patched SDK, with your defines and flavor entrypoint) produces `app.dill`, laid out the way Flutter does:

- `flutter_assets/kernel_blob.bin`, the program
- `flutter_assets/vm_snapshot_data` and `isolate_snapshot_data`
- `AssetManifest.bin`, `FontManifest.json`, fonts and assets from `pubspec.yaml`
- a stub `App` binary compiled with `clang` for `arm64-apple-ios`

No `gen_snapshot` is involved.

</details>

### The AOT compiler

Profile and release compile a whole-program AOT kernel with flutter_tools' arguments and Dart plugin registrant, then `gen_snapshot` writes `App.framework/App`. The dSYM is extracted with `dsymutil` and the binary stripped, as `flutter build ios` does. Native asset frameworks are stripped with `llvm-strip`.

```matrix
Host | iOS gen_snapshot source
macOS | shipped with the Flutter engine
Linux, Windows | verified download from `xcross_gen_snapshot` releases, cached
Any | a compiler pinned in xcross config
```

A cached compiler is revalidated against its release once a day. Offline builds keep using the verified cache. `xcross flutter doctor` reports, per mode, whether the compiler is shipped, cached, pinned, published or missing.

## install

Build, sign and install a **standalone** app that stays on the phone. No debugger is attached, and over USB `xcross tunnel` is not needed because install goes straight through `usbmuxd`.

```sh tab="Release (default)"
xcross flutter install
```

```sh tab="Profile"
xcross flutter install --profile
```

```sh tab="Prebuilt .app"
xcross flutter install --app build/xcross-ios/my_app.app
```

```sh tab="Over Wi-Fi"
xcross flutter install --wifi -u 00008110-001A2B3C4D5E6F70
```

The default is `--release`, unlike `run` and `build`. With `--app`, xcross reads `CFBundleIdentifier` from the bundle's `Info.plist`, signs and installs it. `--app` cannot be combined with a build mode.

> [!WARNING]
> `--debug` installs a JIT app that **cannot launch without an attached debugger**. xcross warns about it. Use `flutter run` for debug.

`install` takes the same build flags as `build` (`--flavor`, defines, `--build-name`, `--build-number`, tree shaking, `--split-debug-info`, `--obfuscate`) and the same device flags as `run` (`-d`, `-u`, `--usb`, `--wifi`, `--device-connection`, `-v`). It ends with `Installed <bundle id> on <device>`.

## precache

```sh
xcross flutter precache                 # --mode all (default)
xcross flutter precache --mode release
```

Downloads the iOS engine artifacts for each mode, and for profile and release the iOS AOT compiler, for the Flutter SDK the current project resolves. Use it to bake CI images or prepare a machine that will build offline. Each compiler line says where it came from: `shipped with the Flutter engine`, `already cached`, `pinned in xcross config` or `downloaded`.

`--mode` takes `debug`, `profile`, `release` or `all`. To drop artifacts for engines no SDK uses any more, see `xcross cache prune` in [Caching](caching.md).

## clean

```sh
xcross flutter clean
```

Deletes this project's xcross build caches, for both device and simulator targets:

- `xcross-native-assets`, the native-assets output
- `xcross-asset-catalog`, the compiled `Assets.car` cache
- the project's SwiftPM plugin workspace, kept under the xcross cache (`XCROSS_CACHE_DIR` when set) in `swiftpm/<project key>`

It prints `No xcross Flutter build caches found` when there is nothing to remove. It does not touch the global engine cache, the Darwin SDK, or Flutter's own `build/` output. Run it after switching Swift toolchains or when a plugin build is stuck in a bad state.

## Troubleshooting

<details>
<summary>"release builds need the iOS AOT compiler, which this xcross host does not provide."</summary>

No `gen_snapshot` for this host and Flutter version. Check `xcross flutter doctor` for the `AOT compiler` rows. Debug builds are unaffected. Try `xcross flutter precache --mode release` with network access.

</details>

<details>
<summary>Release build fails offline</summary>

Precache while online, then build offline:

```sh
xcross flutter precache
```

</details>

<details>
<summary>Wrong bundle id or settings with a flavor</summary>

xcross uses the Xcode build configuration `<Mode>-<flavor>` (for example `Release-prod`) from `ios/Runner.xcodeproj`. Make sure that configuration exists and sets `PRODUCT_BUNDLE_IDENTIFIER`. Bundle id resolution order: a literal `CFBundleIdentifier` in `ios/Runner/Info.plist`, then the application target's `PRODUCT_BUNDLE_IDENTIFIER`. See [Bundle identity](bundle-identity.md).

</details>

## Related

```cards
play | flutter run | Debug with hot reload on a device. | flutter-run.md
layers | Flutter plugins | SwiftPM and CocoaPods plugin registration. | flutter-plugins.md
key | Code signing | Profiles, certificates, entitlements. | code-signing.md
archive | Caching | Engine cache, AOT compilers, prune. | caching.md
```
