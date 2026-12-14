---
title: flutter doctor
description: One read-only command that checks your Flutter project, iOS toolchain, Darwin SDK, AOT compilers, Apple account and devices before you build.
---

`xcross flutter doctor` checks everything a Flutter build and device run needs, without building or running anything. Run it from your project root after setup, after a toolchain change, and whenever a build fails in a way you don't recognize.

```sh
xcross flutter doctor
```

```flow
flutter | Flutter project | pubspec, entrypoint, SDK, packages, AOT compilers
wrench | iOS toolchain | Swift, clang, linker, Darwin SDK
smartphone | Deployment | device tools, auth, devices
```

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross flutter doctor</div>

```text
[✓] Flutter project
    ✓ Project                  my_app
    ✓ Entrypoint               /home/me/my_app/lib/main.dart
    ✓ Flutter SDK              /home/me/flutter
    ✓ Packages                 Resolved
                               /home/me/my_app/.dart_tool/package_config.json
    ✓ AOT compiler (profile)   Cached
                               /home/me/.cache/xcross/...
    ✓ AOT compiler (release)   Cached
                               /home/me/.cache/xcross/...

[✓] iOS toolchain
    ✓ Host                     linux is supported.
    ✓ swift                    /usr/bin/swift
    ✓ clang++                  /usr/bin/clang++
    ✓ iOS clang                Ready
                               /usr/bin/clang
    ✓ iOS linker               Ready (LLD 20.1)
                               /usr/bin/ld64.lld
    ✓ Darwin SDK               Installed
                               /home/me/.cache/xcross/...
    ✓ SwiftPM archiver         LLVM version 20.1.0
                               /usr/bin/llvm-ar
    ✓ llvm-lipo                LLVM version 20.1.0
                               /usr/bin/llvm-lipo
    ✓ llvm-strip               LLVM version 20.1.0
                               /usr/bin/llvm-strip

[!] Deployment
    ✓ Device tools             /home/me/.local/bin/pymobiledevice3
    ✓ Authentication           Apple ID session is available.
    ! Device                   No connected iOS device found.

✓ Doctor found 1 warning.
```

</div>

## Reading the result

```matrix
Mark | Meaning
`✓` | Ready.
`!` | Warning. Builds may work, but something is missing or unverified.
`✗` | Failure. Fix it before building.
```

Each section header carries its worst status. The summary line reads `No issues found.` or `Doctor found N failures and M warnings.` Any failure makes the command **exit non-zero**, so you can gate CI on it. Warnings alone exit cleanly.

Sections run independently. A section that throws reports its error as one failure, and the rest still run. On a terminal each section shows a spinner while it runs. With `-v` you get the verbose log instead.

## Checks

### Flutter project

| Check                             | Passes when                                                                                                      | If not                                                                                                              |
| --------------------------------- | ---------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| Project                           | `pubspec.yaml` exists and parses. Shows the package name.                                                        | Warning `No pubspec.yaml in the current directory.` (only the SDK is checked then) or failure with the parse error. |
| Entrypoint                        | `lib/main.dart` exists.                                                                                          | Failure `lib/main.dart does not exist.`                                                                             |
| Flutter SDK                       | The resolved SDK contains the Flutter launcher and `flutter_tools`. Checked even outside a project.              | Failure with the missing files and the SDK root. Set `roots.flutterSdk` or `FLUTTER_ROOT` to the real SDK directory if a shim cannot resolve it. |
| Packages                          | `.dart_tool/package_config.json` is found (workspace roots included). Shows `Resolved` and the path.             | Warning ``No package_config.json; `flutter pub get` will be required.``                                             |
| AOT compiler (profile), (release) | An iOS `gen_snapshot` for this Flutter version is available. Only shown when the Flutter SDK resolves.           | Warning with the reason, usually ending `Debug builds are unaffected.`                                              |

The AOT compiler rows report where the compiler would come from:

```matrix
Message | Meaning
`Shipped with the Flutter engine` | Found in the SDK's engine artifacts (macOS).
`Cached` | Already downloaded and verified.
`Pinned in xcross config` | A path you set in config.
`Published; downloaded on the first build` | Available upstream. The row adds that `xcross flutter precache` fetches it now.
warning | Unavailable for this host or Flutter version, or the network check failed.
```

### iOS toolchain

| Check                         | Passes when                                                                                        | If not                                                                                                                                                                               |
| ----------------------------- | -------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Host                          | The host OS and architecture are supported.                                                        |                                                                                                                                                                                      |
| `swift`, `clang++`             | Found on `PATH` or in xcross's LLVM tool directories.                                              | ``Not found. Run `xcross setup` after installing Swift.``                                                                                                                            |
| Swift version                 | No row: it appears only when Swift is below the host minimum. See [Requirements](requirements.md). | Failure naming the version.                                                                                                                                                          |
| Swift environment             | Host-specific Swift checks pass (rows vary by host).                                               | Failure with the error.                                                                                                                                                              |
| iOS clang                     | A clang for the installed iPhoneOS SDK resolves.                                                   | Failure, for example `Darwin SDK is not installed.`                                                                                                                                  |
| iOS linker                    | `ld64.lld` resolves and is not a version with the selector stub defect. Shows the LLD version.     | Warning for a defective linker, failure if missing.                                                                                                                                  |
| Darwin SDK                    | The SDK bundle is valid and matches the current Swift toolchain.                                   | ``Missing or incomplete. Run `xcross sdk install <Xcode.xip>`.``, a toolchain mismatch ending ``Reinstall it with `xcross sdk install <Xcode.xip>`.``, or Swift too old for the SDK. |

The Darwin SDK check also repairs SDKs installed before xcross rewrote text stubs, and says so: `Installed (rewrote N text stubs for this linker)`. Doctor reports the SDK the build will actually get.

Doctor runs `--version` on the LLVM tools the build resolves, rather than only checking whether their names appear on `PATH`:

- **SwiftPM archiver**: a missing or invalid archiver is a failure. This also catches an `llvm-ar` symlink that resolves to the `swiftly` dispatcher instead of LLVM. Swift and Compose doctor run this check too.
- **`llvm-lipo`**: missing or invalid is a failure because Flutter uses it to thin universal native frameworks.
- **`llvm-strip`**: missing is a warning because profile and release builds can keep local symbols. An executable that is present but unusable is a failure.

### Deployment

| Check          | Passes when                                                                                    | If not                                                                                                                                                                                         |
| -------------- | ---------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Device tools   | `pymobiledevice3` resolves.                                                                    | Failure. The rest of the section is skipped.                                                                                                                                                   |
| Authentication | An Apple ID session or App Store Connect key is usable.                                        | ``No credentials found. Run `xcross auth`.``, `Apple ID session is unusable: <error>` or `App Store Connect credentials are unusable: <error>`                                                 |
| Device         | Each connected device runs iOS 17 or later. One row per device: `<name> (<udid>) runs iOS 18.` | Warning `No connected iOS device found.`, warning `Discovery failed: <error>`, warning `<name> (<udid>): could not read the iOS version.`, failure `runs iOS 16; iOS 17 or later is required.` |

> [!NOTE]
> Doctor never changes your project, never runs `flutter pub get`, and never pairs or tunnels a device. The only side effects are the Darwin SDK text-stub repair and a network check for published AOT compilers.

## Fixing what it finds

```steps
Toolchain missing | xcross setup | Installs host tools. Swift itself must be installed first.
Darwin SDK missing or mismatched | xcross sdk install ~/Downloads/Xcode.xip | Re-run after any Swift change.
Packages not resolved | flutter pub get | Or let the next build run it.
AOT compiler not cached | xcross flutter precache | Only needed for profile and release.
No credentials | xcross auth --apple-id you@example.com | See [Authentication](authentication.md).
No device | xcross tunnel | Connect, unlock, trust. See [Tunnel](tunnel.md).
```

## Related

```cards
wrench | Setup | What `xcross setup` installs. | setup.md
archive | Darwin SDK | Extracting and maintaining the SDK. | darwin-sdk.md
shield | Requirements | Hosts, Swift, LLVM, iOS versions. | requirements.md
help | Troubleshooting | When a check stays red. | troubleshooting.md
```
