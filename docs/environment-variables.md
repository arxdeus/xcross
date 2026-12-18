---
title: Environment variables
description: Every environment variable xcross reads, grouped by purpose, with defaults, so you can script and tune it precisely.
---

xcross works with no environment variables set. The ones below override behavior for one run, tune a cache, or adapt xcross to CI and containers. Anything you set once for every run belongs in the [configuration](configuration.md) instead.

```cards
key | Signing | `XCROSS_OFFLINE`, `XCROSS_BUNDLE_ID`, `XCROSS_APP_GROUP`, `XCROSS_ANISETTE_URL`
settings | Config and paths | `XCROSS_CONFIG`, `XCROSS_CACHE_DIR`, XDG and Windows roots
kotlin | Compose | `KN_VERSION`, `KONAN_DATA_DIR`, `XCROSS_NO_KONAN_CACHE`, `JAVA_HOME`
smartphone | Device | `XCROSS_TUNNEL_MODE`, `XCROSS_DDI_DIR`, `USBMUXD_SOCKET_ADDRESS`
refresh | Updates and output | `XCROSS_EVENTS`, `XCROSS_NO_UPDATE_CHECK`, `GITHUB_TOKEN`, `CI`
download | Installers | `XCROSS_VERSION`, `INSTALL_DIR`, `XCROSS_*_VERSION`
```

```sh tab="POSIX"
XCROSS_OFFLINE=1 xcross flutter run
```

```powershell tab="PowerShell"
$env:XCROSS_OFFLINE = '1'; xcross flutter run
```

## Signing and identity

| Variable                 | Default                        |                                                                                                                                                                                                      |
| ------------------------ | ------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `XCROSS_OFFLINE`         | unset                          | `1` skips Apple and signs from the cached certificate and profile. See [Working offline](authentication.md#working-offline)                                                                          |
| `XCROSS_BUNDLE_ID`       | unset                          | `original` or `prefixed` for this run. Wins over the saved `bundle_id`. See [App ID on first device run](cli.md#app-id-on-first-device-run)                                                          |
| `XCROSS_APP_GROUP`       | unset                          | An App Group the team already has, used with an App Store Connect API key, which cannot create one. See [App extensions](app-extensions.md)                                                          |
| `XCROSS_ANISETTE_URL`    | `https://mac-ani.jkcoxson.com` | Omnisette server for Apple ID login. Same as `xcross auth --anisette-url`                                                                                                                            |
| `XCROSS_SESSION_BINDING` | machine-bound                  | `key-only` stops binding saved sessions to the machine id, for containers and CI images whose machine id changes every run. The config directory then becomes portable together with its `local.key` |

> [!WARNING]
> With `XCROSS_SESSION_BINDING=key-only`, anyone holding a copy of the config directory holds your session. Treat it like a secret.

## Configuration and paths

| Variable              | Default                       |                                                                                                                                  |
| --------------------- | ----------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `XCROSS_CONFIG`       | `<config>/xcross/config.yaml` | Path to the [config file](configuration.md#where-it-lives). Honored even if the file does not exist yet. IDE launches inherit it |
| `XCROSS_CACHE_DIR`    | `<cache>/xcross`              | Root for the iOS AOT compiler cache and SwiftPM workspaces. See [Caching](caching.md)                                            |
| `XDG_CONFIG_HOME`     | `~/.config`                   | Config root on Linux and macOS (fallback on Windows)                                                                             |
| `XDG_CACHE_HOME`      | `~/.cache`                    | Cache root on Linux and macOS (fallback on Windows)                                                                              |
| `APPDATA`             |                               | Config root on Windows                                                                                                           |
| `LOCALAPPDATA`        |                               | Cache root on Windows                                                                                                            |
| `HOME`, `USERPROFILE` |                               | Home directory, used for the fallbacks above and `~/.konan`                                                                      |
| `PATH`                |                               | Where every tool not named in the config is found. `environment.PATH` in the config is prepended for child processes             |

## Flutter

| Variable        | Default             |                                                                                                                           |
| --------------- | ------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| `FLUTTER_ROOT`  | `flutter` on `PATH` | Flutter SDK. `roots.flutterSdk` in the config sets it for you. `cache prune` keeps this SDK's engine                      |
| `XCROSS_RUNNER` | `project` | Set to `shim` to use the generic runner instead of compiling the project's `ios/Runner` sources. See [Flutter plugins](flutter-plugins.md). |

## DartNative

| Variable | Default | Use |
| --- | --- | --- |
| `DN_ROOT` | SDK containing `dn` on `PATH` | Select a [DartNative SDK](dartnative.md#set-up-your-tools). Use its root directory, not `bin`. |

## Compose Multiplatform

| Variable                  | Default                       |                                                                                                  |
| ------------------------- | ----------------------------- | ------------------------------------------------------------------------------------------------ |
| `KN_VERSION`              | from the project              | Kotlin/Native version. Otherwise check `[versions]` in `gradle/libs.versions.toml`, then root `libs.versions.toml`, then `gradle.properties`. |
| `KONAN_DATA_DIR`          | `~/.konan`                    | Kotlin/Native data and caches. `roots.konanData` sets it                                         |
| `XCROSS_KONAN_DATA_DIR`   |                               | Same, consulted after `KONAN_DATA_DIR`                                                           |
| `XCROSS_NO_KONAN_CACHE`   | unset                         | `1` disables Kotlin/Native dependency caches, a way out if a cache build breaks                  |
| `XCROSS_KONAN_CACHE_JOBS` | CPU count / 4, clamped to 1-2 | How many dependency caches build at once. Each `konanc` can peak near 3.5 GB                     |
| `JAVA_HOME`               |                               | JDK 21+ for Gradle. `roots.javaHome` sets it                                                     |

## Device

| Variable                 | Default                         |                                                                                                                          |
| ------------------------ | ------------------------------- | ------------------------------------------------------------------------------------------------------------------------ |
| `XCROSS_TUNNEL_MODE`     | `auto`                          | `auto`, `kernel` or `userspace`. `auto` prefers the kernel tunnel and falls back to the userspace one                    |
| `XCROSS_DDI_DIR`         | `<config>/xcross/DeviceSupport` | Developer Disk Image folder (`DeveloperDiskImage.dmg` and `.signature`) for iOS 15/16 launch. Checked after `--ddi`     |
| `USBMUXD_SOCKET_ADDRESS` | system default                  | usbmuxd socket, passed through to `pymobiledevice3`                                                                      |

## Updates and output

| Variable                 | Default      |                                                                                                                           |
| ------------------------ | ------------ | ------------------------------------------------------------------------------------------------------------------------- |
| `XCROSS_EVENTS`          | human output | Set to `ndjson` to write versioned machine-readable events to stdout. See [Machine-readable CLI events](cli-events.md)   |
| `XCROSS_NO_UPDATE_CHECK` | unset        | Any value silences the new-release hint. See [Updates](updates.md)                                                        |
| `CI`                     |         | When present, the update hint is off                                               |
| `SUDO_USER`              |         | When present, the update hint is off so root never writes into your home           |
| `GITHUB_TOKEN`           |         | Sent to the GitHub API when looking up releases, to raise the anonymous rate limit |
| `NO_COLOR`               |         | Disables ANSI colors                                                               |
| `TERM`                   |         | `dumb` disables ANSI output                                                        |

## Installers and setup scripts

Read by `install.sh`, `install.ps1` and the [setup](cli.md#setup) scripts, not by the xcross binary.

| Variable                                                               | Default                          |                                                                                                                                 |
| ---------------------------------------------------------------------- | -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| `XCROSS_VERSION`                                                       | `latest`                         | Release tag to install                                                                                                          |
| `INSTALL_DIR`                                                          | `/usr/local/bin`                 | `install.sh`: where the binary lands                                                                                            |
| `XCROSS_LICENSE_DIR`                                                   | `<prefix>/share/licenses/xcross` | `install.sh`: third-party license notices                                                                                       |
| `XCROSS_INSTALL_DIR`                                                   | `%LOCALAPPDATA%\xcross`          | `install.ps1`: install directory                                                                                                |
| `XCROSS_SWIFT_VERSION`, `XCROSS_LLVM_VERSION`, `XCROSS_PYTHON_VERSION` | pinned                           | Windows `direct` setup: versions to install                                                                                     |
| `XCROSS_SWIFT_SHA256`, `XCROSS_LLVM_SHA256`                            | pinned                           | Windows `direct` setup: expected digests for overridden versions                                                                |
| `XCROSS_LLVM_DIR`                                                      |                                  | Where the pinned LLVM goes when another LLVM is already on `PATH`                                                               |
| `XCROSS_SETUP_ASSUME_YES`                                              |                                  | Set to `1` by `xcross setup --yes` for the script                                                                               |
| `XCROSS_SETUP_RESULT`                                                  |                                  | In the next release (after 2.1.3): file a setup script writes `llvm=<dir>`, `swift=<dir>` lines to, recorded under `toolchains` |

<details>
<summary>Internal variables you should not set</summary>

xcross sets these for its own child processes and shims. They are listed so you recognise them in `-v` output.

| Variable                                                                             | Set for                                                                                 |
| ------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------- |
| `XCROSS_DAP`                                                                         | Runs launched by the IDE debug adapter                                                  |
| `XCROSS_SELF_UPDATE_VERIFY`                                                          | The new binary's self-test during `xcross update`                                       |
| `XCROSS_APPLE_TOOL_*`                                                                | The `xcrun` shim (`CLANG`, `CLANGXX`, `LD`, `LIBTOOL`, `STRIP`, `DSYMUTIL`, `AR`, `CC`) |
| `XCROSS_LD_SHIM_SELF`, `XCROSS_LD_SHIM_DEPTH`                                        | The linker shim                                                                         |
| `XCROSS_MANIFEST_COMPILER`, `XCROSS_MANIFEST_POLICY`, `XCROSS_MANIFEST_COMPILER_LOG` | The SwiftPM manifest compiler                                                           |
| `XCROSS_RSYNC_*`, `XCROSS_OTOOL_*`                                                   | Tool shims used by plugin build scripts                                                 |
| `XCROSS_VERSION`, `XCROSS_RELEASED`, `XCROSS_BUNDLE_MACROS`                          | Build-time defines for `tool/build_xcross.dart`                                         |

</details>

## Related

```cards
settings | Configuration | Make settings permanent in `config.yaml`. | configuration.md
archive | Caching | What `XCROSS_CACHE_DIR` moves. | caching.md
lock | Authentication | Offline signing and anisette. | authentication.md
code | CLI reference | Every command and flag. | cli.md
```
