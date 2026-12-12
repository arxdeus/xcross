---
title: Configuration
description: One optional YAML file that tells every xcross command, and every IDE run, where your tools live.
---

No file, nothing changes. With a file, every xcross process, including IDE-driven runs, uses your declared tools and paths.

```flow
settings | config.yaml | declare once
check | Validate | paths, keys, executables
layers | Overlay | tools · env · roots
code | Every command | terminal + IDE
```

## Where it lives

First hit wins:

```steps
`$XCROSS_CONFIG` | | Honored even if the file doesn't exist yet.
`<config dir>/config.yaml`
`<config dir>/config.yml`
```

| Host          | Config dir                                      |
| ------------- | ----------------------------------------------- |
| Windows       | `%APPDATA%\xcross`                              |
| Linux / macOS | `$XDG_CONFIG_HOME/xcross` or `~/.config/xcross` |

## Commands

```cards
settings | xcross config | Interactive TUI editor. Needs a TTY.
eye | xcross config show | Print the path + normalized YAML.
check | xcross config validate | Check every path. Non-zero on failure.
```

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross config *</div>

```text
 Roots │ Toolchains │ Tools │ Environment │ Setup │ Commands
 ──────────────────────────────────────────────────────────
 > darwinSdk: /opt/xcross/sdk
   flutterSdk: /opt/flutter
   javaHome: /usr/lib/jvm/temurin-21
   konanData: <unset>

 [Save] [Validate] [Discard] [Quit]
```

</div>

```keys
Tab / ← / → | Switch tab
↑ / ↓ | Select
Enter | Edit
s / v / r / q | Save · Validate · Discard · Quit
```

Saves validate first and write atomically.

## The file format

```yaml
roots:
  darwinSdk: "/opt/xcross/sdk"
  flutterSdk: "/opt/flutter"          # Flutter
  javaHome: "/usr/lib/jvm/temurin-21" # Compose
  konanData: "/var/cache/konan"       # Compose
  xcross: "/usr/local/bin/xcross"
toolchains:
  swift: "/opt/swift/usr/bin"
  llvm: ["/usr/lib/llvm-19/bin"]
tools:
  flutter: "/opt/flutter/bin/flutter"
environment:
  PATH: ["/opt/swift/usr/bin"]
setup: "https://example.com/setup.sh"
setup_managers: "/opt/xcross/managers.yaml"
excluded_commands: ["update"]
ios_gen_snapshot:
  "3.35.0":
    release: "/opt/gen_snapshot/gen_snapshot_arm64"
    profile: "/opt/gen_snapshot/gen_snapshot_arm64"
```

Unknown keys are hard errors (`Unknown key $.roots.flutter`), so typos fail fast.

### Every key

| Key                                               | Type                       |                                          |
| ------------------------------------------------- | -------------------------- | ---------------------------------------- |
| `roots.darwinSdk`                                 | path                       | Darwin SDK bundle                        |
| `roots.flutterSdk`                                | path                       | Flutter SDK                              |
| `roots.javaHome`                                  | path                       | JDK for Compose                          |
| `roots.konanData`                                 | path                       | Kotlin/Native data dir                   |
| `roots.xcross`                                    | path                       | Launcher for self re-invocation          |
| `toolchains.swift`                                | dir                        | Swift `bin` directory                    |
| `toolchains.llvm`                                 | dir or list                | LLVM `bin` directories                   |
| `tools.<name>`                                    | executable                 | Override one tool by name                |
| `environment.<NAME>`                              | string, or list for `PATH` | Allowlisted child environment            |
| `setup`                                           | path or URL                | One setup script, wins over the manifest |
| `setup_managers`                                  | path or URL                | Replacement setup manifest               |
| `excluded_commands`                               | list                       | Commands to hide                         |
| `ios_gen_snapshot.<version>.release` / `.profile` | executable                 | Pinned iOS AOT compiler                  |

### roots

| Key          | Used for                                              |
| ------------ | ----------------------------------------------------- |
| `darwinSdk`  | Darwin SDK bundle                                     |
| `flutterSdk` | Flutter SDK, exported as `FLUTTER_ROOT`               |
| `javaHome`   | JDK for Compose, exported as `JAVA_HOME`              |
| `konanData`  | Kotlin/Native cache, exported as `KONAN_DATA_DIR`     |
| `xcross`     | Launcher used when xcross or an IDE re-invokes itself |

### toolchains, tools

`toolchains.swift` is one bin directory, `toolchains.llvm` one or many. They are searched before `PATH`. `tools` overrides single executables by name (`Flutter.EXE` = `flutter`), and each must exist and be executable.

`tools.OpenAppleMacrosServer` points xcross at your own build of the Apple macro server (SwiftUI, `#Preview`, FoundationModels) instead of the one bundled with the release.

### environment

Allowlist only: `PATH` · `CC` · `CXX` · `SWIFT_EXEC` · `SWIFT_EXEC_MANIFEST` · `JAVA_HOME` · `FLUTTER_ROOT` · `KONAN_DATA_DIR` · `LIBRARY_PATH` · `C_INCLUDE_PATH` · `CPLUS_INCLUDE_PATH`. `PATH` entries are **prepended**.

Some tool names worth knowing: `flutter`, `swift`, `clang`, `clang++`, `ld64.lld`, `llvm-ar`, and `pymobiledevice3` (from the next release after 2.1.3, xcross no longer installs it at runtime, so point this at an existing binary if `xcross setup` did not install one).

### setup

A local path or URL. Replaces the manifest-driven `xcross setup` with one script. Remote scripts must be `https`, or `http` on loopback (`localhost`, `127.0.0.1`, `::1`). They are cached by SHA-256, and `xcross update` refreshes them. Before running, xcross prints the script's name, source and SHA-256 and asks. `--yes` skips the prompt and is required without a terminal.

`setup_managers` (absolute path or URL, in the next release after 2.1.3) replaces the default manifest, `setup/managers.yaml` fetched from the xcross release tag. Each entry names the hosts it serves, a command to detect it, its script and an optional `interpreter`. A script can report tool directories (`llvm=<dir>`, `swift=<dir>`) through `XCROSS_SETUP_RESULT`, which xcross records under `toolchains`.

### ios_gen_snapshot

Pins your own iOS AOT compiler for profile and release builds. Keys are a Flutter version or engine revision. Each value takes `release` and/or `profile`. A pin wins over the downloaded compiler, and `xcross flutter doctor` reports it as pinned. See [Flutter build](flutter-build.md).

### excluded_commands

Hides commands from help, completion and dispatch. Handy for locked-down images.

## Project settings

Per-project settings are committed with the project, not kept in `config.yaml`. xcross reads `xcross_project.yaml` when it exists, otherwise the `xcross:` section of `pubspec.yaml`. A project with neither (a Compose app, say) gets a new `xcross_project.yaml`. Edits keep the rest of the file, comments included.

```yaml tab="pubspec.yaml"
xcross:
  bundle_id: original          # or prefixed
  roots:
    flutterSdk: .fvm/flutter_sdk
```

```yaml tab="xcross_project.yaml"
bundle_id: prefixed
ios_app_dir: app/iosApp        # Compose
```

| Key                |                                                                                                                                                                                                                                                                            |
| ------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `bundle_id`        | `original` or `prefixed`. Saved on the first device run. See [App ID on first device run](cli.md#app-id-on-first-device-run)                                                                                                                                               |
| `roots.flutterSdk` | Per-project Flutter SDK. Relative paths resolve against the project and symlinks are followed. Use it for FVM (`.fvm/flutter_sdk`) or puro (an absolute env path), which xcross does not detect in the next release (after 2.1.3) (2.1.3 still detects `.fvm/flutter_sdk`) |
| `ios_app_dir`      | Compose, in the next release (after 2.1.3): the iOS app folder, relative to the project root. Same as `--ios-app-dir`. A configured folder that does not exist fails the build                                                                                             |

### `xtool.yml` vs `xcross_project.yaml`

For SwiftPM and Xcode projects (`xcross swift`), xcross keeps `xtool.yml` and `xcross_project.yaml` **strictly separate**:

| File                  | Owner                      | Purpose                                                                                      | Keys                                                                                             |
| --------------------- | -------------------------- | -------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------ |
| `xtool.yml`           | Your project (`xtool` v1)  | Optional SwiftPM / Xcode app manifest read by `xcross swift` (never modified by xcross)      | `version: 1`, `orgID`, `bundleID`, `product`, `project`, `scheme`, `infoPath`, `entitlementsPath`, `iconPath`, `resources`, `skipLSP`, `extensions` |
| `xcross_project.yaml` | `xcross` project settings  | Stores xcross-specific state such as the first-run App ID registration choice (`bundle_id`)  | `bundle_id: original\|prefixed`, `roots.flutterSdk`, `ios_app_dir`                               |

- `xtool.yml` requires `version: 1` and rejects unknown keys so typos fail fast (and `bundleID` in `xtool.yml` is an app identifier string like `com.acme.MyApp`, not `original`/`prefixed`).
- `xcross` never reads `bundle_id` from `xtool.yml` and never writes `bundle_id` into `xtool.yml` — saving your first-run choice always goes to `xcross_project.yaml` so `xtool.yml` stays untouched and compatible with upstream `xtool`.
- `xtool.yml` is optional for SwiftPM packages and not needed at all for standalone `.xcodeproj` / `.xcworkspace` projects. See [Swift and Xcode apps](swift.md#swiftpm-and-xtoolyml-apps).

## Variables

`$VAR`, `${VAR}` and `~` on POSIX, `%VAR%` on Windows. Recursive, cycle-checked, and undefined variables are errors.

```yaml
roots:
  flutterSdk: "$HOME/sdks/flutter"
```

## What happens at startup

```flow vertical
eye | Discover | `$XCROSS_CONFIG` → `config.yaml` → `config.yml`
check | Parse + validate | expand variables, check every path
wrench | Apply overlay | tools, env, roots, excluded commands
code | Run your command | children inherit `XCROSS_CONFIG`
```

## Recipes

Complete files. Drop one in, then `xcross config validate`.

<details>
<summary>Pin a second LLVM without touching PATH</summary>

Your distro's default `lld` is too old to link iOS, but a newer one sits beside it. Point
xcross at that one only, leaving the rest of the system alone.

```yaml
toolchains:
  llvm:
    - "/usr/lib/llvm-19/bin"
```

</details>

<details>
<summary>Use a Flutter SDK that isn't installed globally</summary>

A checkout in your home directory, not on `PATH`. Set the root so xcross knows the SDK
layout, and the tool so it invokes the right binary.

```yaml
roots:
  flutterSdk: "$HOME/sdks/flutter"
tools:
  flutter: "$HOME/sdks/flutter/bin/flutter"
```

</details>

<details>
<summary>Keep several Flutter versions side by side</summary>

One file per version, selected by an environment variable. Nothing is installed or
symlinked, and switching is instant.

```sh
# ~/.config/xcross/flutter-3.29.yaml and flutter-3.35.yaml
XCROSS_CONFIG=~/.config/xcross/flutter-3.35.yaml xcross flutter run
```

Point your shell at one for the whole session:

```sh
export XCROSS_CONFIG=~/.config/xcross/flutter-3.35.yaml
```

</details>

<details>
<summary>Pin the whole toolchain explicitly</summary>

Nothing on `PATH` is trusted: every tool is named outright, so a system upgrade cannot
silently swap a compiler underneath your builds. `update` and `setup` are removed because
this host is provisioned elsewhere.

```yaml
roots:
  darwinSdk: "/opt/xcross/xcross-darwin.artifactbundle"
  flutterSdk: "/opt/flutter"
  xcross: "/usr/local/bin/xcross"
toolchains:
  swift: "/opt/swift/usr/bin"
  llvm:
    - "/usr/lib/llvm-19/bin"
tools:
  flutter: "/opt/flutter/bin/flutter"
  swift: "/opt/swift/usr/bin/swift"
  clang: "/usr/lib/llvm-19/bin/clang"
  "clang++": "/usr/lib/llvm-19/bin/clang++"
  "llvm-ar": "/usr/lib/llvm-19/bin/llvm-ar"
  "ld64.lld": "/usr/lib/llvm-19/bin/ld64.lld"
excluded_commands:
  - "update"
  - "setup"
```

> [!TIP]
> Run `xcross config validate` right after provisioning. It fails in a second on a bad
> path, instead of thirty minutes into a build.

</details>

<details>
<summary>A managed developer fleet</summary>

Hosts provision themselves from a script you control, and the self-updater is removed so the
binary stays owned by your package manager. `xcross setup` runs the script and nothing else.

```yaml
setup: "https://tools.example.com/xcross/setup.sh"
excluded_commands:
  - "update"
```

Roll out a new script without running it, then let hosts pick it up on their next setup:

```sh
xcross setup --refresh-script
```

</details>

<details>
<summary>Swift toolchain outside the system prefix</summary>

A swiftly-managed or hand-unpacked toolchain. `toolchains.swift` makes tool lookup prefer
it, `environment.PATH` makes the child processes it spawns agree, and `SWIFT_EXEC` pins the
exact compiler binary used for manifest and build invocations.

```yaml
toolchains:
  swift: "$HOME/.swiftly/toolchains/6.4.0/usr/bin"
environment:
  PATH:
    - "$HOME/.swiftly/toolchains/6.4.0/usr/bin"
  SWIFT_EXEC: "$HOME/.swiftly/toolchains/6.4.0/usr/bin/swift-frontend"
```

</details>

<details>
<summary>Compose Multiplatform on a shared machine</summary>

A JDK that isn't the system default, and a Kotlin/Native cache on a fast or roomy volume
instead of `~/.konan`. Both are exported to Gradle and the Kotlin compiler for you.

```yaml
roots:
  javaHome: "/usr/lib/jvm/temurin-21"
  konanData: "/mnt/fast/konan"
```

</details>

<details>
<summary>Windows with a non-default install layout</summary>

Native `%VAR%` expansion, and Windows tool names normalize - `.exe` is stripped, so
`flutter` and `flutter.exe` are the same key.

```yaml
roots:
  flutterSdk: "C:\\src\\flutter"
  darwinSdk: "%APPDATA%\\xcross\\swift-sdks\\xcross-darwin.artifactbundle"
tools:
  flutter: "C:\\src\\flutter\\bin\\flutter.bat"
  clang: "C:\\Program Files\\LLVM\\bin\\clang.exe"
```

</details>

<details>
<summary>Make an IDE match your terminal exactly</summary>

Editors spawn xcross with their own, usually thinner, environment. Setting the launcher root
means the DAP server, hot reload, and the Apple tool shims all re-enter the same binary with
the same configuration attached - so a run from the Debug button behaves identically to one
from your shell.

```yaml
roots:
  xcross: "/usr/local/bin/xcross"
  flutterSdk: "$HOME/sdks/flutter"
```

</details>

<details>
<summary>Try a change without committing to it</summary>

`XCROSS_CONFIG` is honored even when the file does not exist yet, so you can branch your
configuration, edit the copy in the TUI, and throw it away.

```sh
cp ~/.config/xcross/config.yaml /tmp/experiment.yaml
XCROSS_CONFIG=/tmp/experiment.yaml xcross config          # edit the copy
XCROSS_CONFIG=/tmp/experiment.yaml xcross flutter build   # try it
```

</details>

## Troubleshooting

| Message                                          | Cause                                                                               |
| ------------------------------------------------ | ----------------------------------------------------------------------------------- |
| `No xcross configuration found.`                 | `show`/`validate` ran in legacy mode. Create one with `xcross config`.              |
| `Unknown key $.<path>`                           | A typo or an unsupported key. Top-level keys are closed.                            |
| `Root <name> must be an absolute path`           | Relative paths are never accepted.                                                  |
| `Tool <name> is not executable`                  | The override exists but lacks the executable bit or a Windows executable extension. |
| `Environment variable <NAME> is not allowlisted` | Only the listed variables may be exported.                                          |
| `Environment variable <NAME> is not defined`     | A `$VAR` / `%VAR%` reference could not be expanded.                                 |
| `Environment expansion contains a cycle`         | Two values expand into each other.                                                  |
| `Interactive configuration requires a TTY.`      | Use `xcross config show` or `validate` in scripts.                                  |

## Related

```cards
code | Environment variables | One-run overrides such as `XCROSS_CONFIG`. | environment-variables.md
archive | Caching | Where caches live and how to trim them. | caching.md
wrench | Setup | Host scripts and the setup manifest. | setup.md
code | CLI reference | `config`, `config show`, `config validate`. | cli.md
```
