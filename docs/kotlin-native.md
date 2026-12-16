---
title: Kotlin/Native toolchain
description: How xcross downloads, patches, caches and runs Kotlin/Native so Compose iOS apps build on Linux and Windows x64.
label: Kotlin/Native
---

Kotlin/Native only builds iOS code on a Mac out of the box. xcross downloads the official compiler, adds the iOS platform libraries, patches three compiler classes, and points it at the [Darwin SDK](darwin-sdk.md) instead of Xcode.

```flow
download | Maven Central or JetBrains GitHub Releases | `kotlin-native-prebuilt`
layers | iOS overlay | `ios_arm64` from the macOS archive
wrench | Patch | enable Apple targets
zap | Warm-up | compile `hello.kt` once
check | Ready | marker file written
```

## Install

```sh tab="Install"
xcross compose setup
```

```sh tab="Check only"
xcross compose setup --check
```

```sh tab="Refresh"
xcross compose setup --force
```

| Flag              |                                                                    |
| ----------------- | ------------------------------------------------------------------ |
| `--check`         | Check Compose toolchain prerequisites without installing anything. |
| `--force`         | Refresh the Compose Kotlin/Native cache atomically.                |
| `-v`, `--verbose` | Show full toolchain download and warm-up output.                   |

Setup is optional. `compose build` installs the toolchain on demand, which is why `xcross compose doctor` shows a missing Kotlin/Native as a warning, not a failure.

## Which version

xcross uses the Kotlin version of your project, first match wins:

```steps
`KN_VERSION` | | Environment variable, explicit override.
`gradle/libs.versions.toml` | | Key `kotlin`, `kotlinNative` or `kotlin-native` in `[versions]`.
`libs.versions.toml` | | The same keys in `[versions]` at the project root.
`gradle.properties` | | `kotlin.version` or `kotlinNative.version`.
Default | | `2.2.20`.
```

xcross requests each Kotlin/Native archive from Maven Central first. If retries end in HTTP 429 (Too Many Requests), it downloads the same filename from the matching `JetBrains/kotlin` GitHub release. This applies to both the host compiler and the iOS overlay, not Gradle dependencies. A missing Maven archive (HTTP 404 or 410) still fails immediately.

## Where it lives

| Path                                                                                |                                                        |
| ----------------------------------------------------------------------------------- | ------------------------------------------------------ |
| `<root>/kotlin-native-prebuilt-<host>-<version>/`                                   | The compiler distribution.                             |
| `<root>/kotlin-native-prebuilt-<host>-<version>/.xcross-compose-toolchain-complete` | Marker: version, host and archive names.               |
| `<root>/cache/`                                                                     | `KONAN_DATA_DIR` for Gradle and `konanc` dependencies. |

`<root>` is the first set of:

1. `roots.konanData` in [Configuration](configuration.md#recipes), applied as `KONAN_DATA_DIR`
2. `KONAN_DATA_DIR`
3. `XCROSS_KONAN_DATA_DIR`
4. `~/.konan` (`HOME`, else `USERPROFILE`)

## How install works

```flow vertical
download | macOS overlay | `kotlin-native-prebuilt-<version>-macos-aarch64.tar.gz` on Linux and Windows
download | Host archive | `kotlin-native-prebuilt-<version>-<host>.zip` or `.tar.gz`
zap | Warm-up | `fun main() { println("hello") }` with `konanc`
layers | Merge | `konan/targets/ios_arm64` and `klib/platform/ios_arm64` copied in
wrench | Patch the compiler JAR | `kotlin-native-compiler-embeddable.jar`
check | Marker | `.xcross-compose-toolchain-complete`
```

Linux and Windows use their own Kotlin/Native compiler. They copy only the `ios_arm64` files from the Apple Silicon archive for the same Kotlin version. Native macOS installs use only the matching host archive.

Everything is staged in temporary folders and moved into place at the end, so an interrupted install never leaves a half-ready compiler. The completion marker records the archive actually used.

<details>
<summary>The class patches</summary>

Kotlin/Native decides at runtime which targets a host may compile for. On `linux_x64` and `mingw_x64` the Apple targets are disabled. xcross rewrites three classes inside the compiler JAR, in place and idempotently (a marker entry inside the JAR records the patch):

| Class                                           | Patch                                                                | Why                                                                                                                                                                                                       |
| ----------------------------------------------- | -------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `org/jetbrains/kotlin/konan/target/HostManager` | Enable all Apple targets                                             | So `ios_arm64` and `ios_simulator_arm64` are accepted on a Linux or Windows host.                                                                                                                         |
| ObjC export                                     | Methods named `generateWorkaroundForSwiftSR10177` return immediately | The workaround is not needed for the cross-host build.                                                                                                                                                    |
| `AppleConfigurablesImpl`                        | `getDependencies()` returns only `super.getDependencies()`           | With `KONAN_USE_INTERNAL_SERVER=1` the compiler would try to download xcross's local SDK paths as artifacts and get HTTP 404. Keeping the `super` call still declares the compiler's own LLVM dependency. |

A class missing in some Kotlin/Native version is skipped, not fatal.

</details>

## Compiler caches

Without caches, `konanc` compiles the module and every dependency into one LLVM module and hands it to a single clang process. On a real Compose app (about 140 libraries with Compose, Ktor and coroutines) that process reached 11 GB and was killed. xcross does what the Kotlin Gradle plugin does on macOS:

```flow
archive | Dependency caches | one static cache per library
layers | Module cache | per-file
zap | Link | only links caches
```

```cards
layers | Dependency order | Each library builds once with `-p static_cache` after the libraries it depends on.
key | Content keyed | A changed library, dependency or compiler gets a new cache folder.
refresh | Self-pruning | Caches the current plan no longer uses are removed.
alert | Debug configuration only | The caches speed up `--configuration debug`. `--configuration release` builds still work, compiled with `-opt` from scratch, since `-opt` ignores caches.
```

Measured on a 138-library Compose app: the first build spends about 10 minutes caching dependencies (peak 3.4 GB). After that, a changed module builds in about 2.3 minutes with a 3.6 GB peak.

The planner reads `unique_name` from each klib manifest, and detects changes cheaply by size and mtime of the klib file (or every file of an unpacked klib). On Windows, libraries whose names are not valid file names are left uncached.

| Variable                  | Default                        |                                                                   |
| ------------------------- | ------------------------------ | ----------------------------------------------------------------- |
| `XCROSS_NO_KONAN_CACHE`   | unset                          | `1` disables compiler caches, a way out if a cache build breaks.  |
| `XCROSS_KONAN_CACHE_JOBS` | CPU count / 4, between 1 and 2 | Dependency caches built at once. Each `konanc` peaks near 3.5 GB. |

On top of the caches, a stamp over the klibs and compiler arguments skips `konanc` entirely when nothing changed. See [Build and run](compose-run.md#why-it-is-fast).

## Java

Gradle and `konanc` need a **JDK 21+** whose architecture matches the Kotlin/Native host.

```flow
settings | `JAVA_HOME` | or `roots.javaHome`
eye | `java` on PATH | fallback
check | Verify | version ≥ 21, `os.arch` matches
```

xcross runs `java -XshowSettings:properties -version`, reads the major version and `os.arch`, and uses `java.home` as the JDK home. Gradle runs with that JDK's `bin` first on `PATH`.

| Message                                                                    | Fix                                                     |
| -------------------------------------------------------------------------- | ------------------------------------------------------- |
| `Missing JDK 21+. Set JAVA_HOME to a JDK 21+ install or put java on PATH.` | Install a JDK 21 or newer.                              |
| `Found java at ... but it is not Java 21+.`                                | Point `JAVA_HOME` at a newer JDK.                       |
| `JDK architecture ... does not match Kotlin/Native host ...`               | Use an x64 JDK on x64 hosts, so its JNI libraries load. |

## Host support

```matrix
Host | Kotlin/Native host | Compose builds
Linux x64 | `linux-x86_64` + macOS overlay | yes
Windows x64 | `windows-x86_64` + macOS overlay | yes
macOS | `macos-aarch64` or `macos-x86_64` | native host
Linux arm64 | none published | no
Windows ARM64 | none published | no
```

> [!WARNING]
> Linux ARM64 fails with `Compose on Linux ARM64 requires a Kotlin/Native Linux ARM64 host compiler and matching JNI/LLVM dependencies, which upstream does not publish.` `linuxArm64` is a compilation target, not a compiler host. Windows ARM64 fails with `Compose Kotlin/Native toolchain supports Windows x64 only`.

On Windows, `konanc.bat` gets its arguments through an argument file, and Apple tools resolve as `<name>.exe`. Linking works with the official LLVM installer, falling back to `llvm-ar` when `llvm-libtool-darwin` is missing.

## Other tools the build needs

`compose doctor` shows one row per requirement: `Kotlin/Native`, `JDK 21+`, `Gradle`, `swiftc`, `clang`, `Darwin SDK`, `ld64.lld`. Gradle is the project's wrapper (`gradlew`, `gradlew.bat`) or `gradle` on PATH. See [Native toolchain](native-toolchain.md).

## Troubleshooting

<details>
<summary>Kotlin/Native X is not available</summary>

JetBrains has not published that archive on Maven Central. Check `KN_VERSION`, the `[versions]` section of `gradle/libs.versions.toml` or `libs.versions.toml`, and `gradle.properties`. Use a released Kotlin version.

</details>

<details>
<summary>Kotlin X is not supported by xcross on linux-x86_64 hosts</summary>

The Apple Silicon archive is missing for that Kotlin version. Linux and Windows need its `ios_arm64` platform libraries. Check the version or use a release that publishes `macos-aarch64`, such as `2.2.20`.

</details>

<details>
<summary>Missing complete Kotlin/Native compiler cache</summary>

The marker file is absent or from a different version or host. Reinstall:

```sh
xcross compose setup --force
```

</details>

<details>
<summary>A dependency cache build crashes or runs out of memory</summary>

Lower parallelism, or disable caches for one build:

```sh
XCROSS_KONAN_CACHE_JOBS=1 xcross compose build
XCROSS_NO_KONAN_CACHE=1 xcross compose build
```

`xcross compose clean` removes the project's own caches.

</details>

## Related

```cards
play | Build and run | Commands and the watch loop. | compose-run.md
kotlin | Compose overview | The whole Compose feature. | compose.md
layers | Darwin SDK | SDK headers and libraries for iOS. | darwin-sdk.md
wrench | Native toolchain | swiftc, clang and ld64.lld. | native-toolchain.md
settings | Configuration | `roots.javaHome` and `roots.konanData`. | configuration.md
```
