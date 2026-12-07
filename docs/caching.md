---
title: Caching
description: Know every cache xcross keeps, where it lives, and how to trim it safely without losing work.
---

xcross caches downloads and build intermediates so the second build is fast and the hundredth works offline. This page lists every cache, the command that owns it, and what is safe to delete by hand.

```cards
download | Shared caches | Flutter engine artifacts, AOT compilers, SwiftPM workspaces, setup scripts. One copy per machine.
layers | Project caches | Native assets, asset catalogs and Compose output under the project's `build/`.
key | Config dir state | Darwin SDK, Apple sessions and signing material. Not a cache, so never pruned.
refresh | Prune and clean | `cache prune`, `flutter clean`, `compose clean`, `sdk clean`, `auth clean`.
```

## Where caches live

Two roots, both resolved from the environment:

| Host    | Cache root `<cache>`                                       | Config root `<config>`                                  |
| ------- | ---------------------------------------------------------- | ------------------------------------------------------- |
| Linux   | `$XDG_CACHE_HOME`, else `~/.cache`                         | `$XDG_CONFIG_HOME`, else `~/.config`                    |
| macOS   | `$XDG_CACHE_HOME`, else `~/.cache`                         | `$XDG_CONFIG_HOME`, else `~/.config`                    |
| Windows | `%LOCALAPPDATA%`, else `%XDG_CACHE_HOME%`, else `~\.cache` | `%APPDATA%`, else `%XDG_CONFIG_HOME%`, else `~\.config` |

`XCROSS_CACHE_DIR` replaces `<cache>/xcross` for the AOT compiler cache and SwiftPM workspaces. See [Environment variables](environment-variables.md).

## The inventory

```matrix
Cache | Path | Owner | Safe to delete
Flutter engine artifacts | `<cache>/xcross/flutter-engine/<engine>/` | `cache prune` | yes, refetched on next build
iOS AOT compilers | `<cache>/xcross/gen-snapshot/<engine>/<mode>/<platform>/` | `cache prune` | yes, refetched on next AOT build
SwiftPM workspaces | `<cache>/xcross/swiftpm/<hash>` | `flutter clean` | yes, rebuilt
SwiftPM binary artifacts, gate evidence | `<cache>/xcross/swiftpm/` | manual | yes, rebuilt
Manifest compiler | `<cache>/xcross/manifest-compiler/<key>` | manual | yes, rebuilt
Setup scripts | `<cache>/setup-scripts/` | `setup --refresh-script`, `update` | yes, refetched (needs network)
Flutter native assets | `build/.../xcross-native-assets` | `flutter clean` | yes
Flutter asset catalog | `build/.../xcross-asset-catalog` | `flutter clean` | yes
Compose output | `build/xcross-ios`, `build/xcross-ios-simulator`, `build/xcross-compose`, `iosApp/.build/runner` | `compose clean` | yes
Kotlin/Native | `~/.konan` (or `KONAN_DATA_DIR`, `roots.konanData`) | Gradle, `compose setup --force` | shared with Gradle, never pruned
Darwin SDK | `<config>/xcross/swift-sdks/xcross-darwin.artifactbundle` | `sdk clean` | only if you still have the `Xcode.xip`
Apple sessions, keys, profiles | `<config>/xcross/` | `auth clean` | breaks offline signing until next online run
Update check | `<config>/xcross/update_check.json` | xcross | yes
```

> [!IMPORTANT]
> The config directory is state, not cache. Deleting `<config>/xcross` wholesale signs you out, drops your Darwin SDK and your `config.yaml`. Use the specific clean commands instead.

## cache prune

Trims Flutter engine artifacts and iOS AOT compilers left behind by Flutter versions you no longer use.

```sh
xcross cache prune --dry-run           # list what would go
xcross cache prune                     # remove entries unused for 30+ days
xcross cache prune --older-than 0      # anything not used by a Flutter SDK xcross can find
```

| Flag                  | Default |                                                                                |
| --------------------- | ------- | ------------------------------------------------------------------------------ |
| `--dry-run`           | off     | List what would be removed without removing anything                           |
| `--older-than <days>` | `30`    | Only remove entries unused for at least this many days. Must be a whole number |

### How prune decides

```flow
smartphone | Find SDKs | config, `FLUTTER_ROOT`, `PATH`
cpu | Read engines | `engine.version` / `engine.stamp`
eye | Scan cache | one entry per 40-hex engine
check | Keep in-use + recent | delete the rest
```

An entry is removed only when **both** hold:

- its engine revision belongs to none of the Flutter SDKs xcross can discover, and
- it was not used for `--older-than` days.

xcross finds SDKs from `roots.flutterSdk` and `tools.flutter` in your [configuration](configuration.md), `FLUTTER_ROOT`, and the `flutter` on `PATH`. SDKs pinned per project in `xcross_project.yaml` are not visible from there, which is why the age limit exists.

"Last used" comes from the `.last_used` stamp the engine cache writes on every build and the `last_used` field the compiler resolver records on every hit. Entries written before xcross recorded uses fall back to the directory's modification time.

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross cache prune --dry-run</div>

```text
Scanning the xcross cache
Would remove flutter-engine 1e9a811b  412 MB  ~/.cache/xcross/flutter-engine/1e9a811b...
Would remove gen-snapshot 1e9a811b  38.2 MB  ~/.cache/xcross/gen-snapshot/1e9a811b...
Would free 450 MB (3 kept)
```

</div>

> [!WARNING]
> With no Flutter SDK found, prune warns `No Flutter SDK was found, so only the age limit protected entries.` Set `FLUTTER_ROOT` or put `flutter` on `PATH` first.

A directory that cannot be deleted is kept and counted as kept. Removed compilers download again on the next AOT build.

## Per-project clean

```sh tab="Flutter"
xcross flutter clean
```

```sh tab="Compose"
xcross compose clean
```

```sh tab="SDK"
xcross sdk clean
```

```sh tab="Auth"
xcross auth clean
```

- **`flutter clean`** removes, for both device and simulator targets, the project's `xcross-native-assets` and `xcross-asset-catalog` build directories and its SwiftPM workspace. Prints `No xcross Flutter build caches found` when there is nothing.
- **`compose clean`** removes `build/xcross-ios`, `build/xcross-ios-simulator`, `build/xcross-compose` and `iosApp/.build/runner`. Kotlin/Native caches inside those go too, `~/.konan` does not.
- **`sdk clean`** removes the installed Darwin SDK plus leftover backup or staging copies of an interrupted install.
- **`auth clean`** removes `appstoreconnect.json`, `grandslam-session.json`, `anisette-state.json`, `local.key`, `adi/` and `signing/` from the config directory. Nothing else.

Missing paths are skipped, so running a clean twice is a no-op. Symlinks are removed, never followed.

## Prepare caches ahead of time

For CI images and offline laptops, fill the Flutter caches before the first build:

```sh
xcross flutter precache --mode all     # debug | profile | release | all
xcross compose setup                   # Kotlin/Native toolchain
```

<details>
<summary>Why Kotlin/Native is never pruned</summary>

`~/.konan` holds the Kotlin/Native compiler and its dependency caches. Gradle builds outside xcross share it, so xcross leaves it alone. To rebuild xcross's Kotlin/Native cache atomically, run `xcross compose setup --force`. To skip dependency caches entirely when one breaks, set `XCROSS_NO_KONAN_CACHE=1`.

</details>

<details>
<summary>Moving the cache to another disk</summary>

Set `XDG_CACHE_HOME` (POSIX) or `LOCALAPPDATA` (Windows) to move every root, or `XCROSS_CACHE_DIR` for the compiler and SwiftPM caches only. For Kotlin/Native set `roots.konanData` in the [configuration](configuration.md).

</details>

## Related

```cards
settings | Configuration | Roots, tools and the Kotlin/Native data dir. | configuration.md
code | Environment variables | `XCROSS_CACHE_DIR` and friends. | environment-variables.md
wrench | Troubleshooting | Fix stale output and broken caches. | troubleshooting.md
code | CLI reference | Every command and flag. | cli.md
```
