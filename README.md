<div align="center">

# xcross

[![Integration Tests](https://img.shields.io/github/actions/workflow/status/arxdeus/xcross/integration.yml?branch=main&style=flat-square&label=tests)](https://github.com/arxdeus/xcross/actions/workflows/integration.yml)
[![Latest release](https://img.shields.io/github/v/release/arxdeus/xcross?style=flat-square&label=release)](https://github.com/arxdeus/xcross/releases)
[![GitHub stars](https://img.shields.io/github/stars/arxdeus/xcross?style=flat-square&label=stars)](https://github.com/arxdeus/xcross/stargazers)
[![Open issues](https://img.shields.io/github/issues/arxdeus/xcross?style=flat-square)](https://github.com/arxdeus/xcross/issues)
![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20Linux-3C873A?style=flat-square)
[![License: AGPL v3](https://img.shields.io/badge/License-AGPL_v3-blue.svg?style=flat-square)](https://www.gnu.org/licenses/agpl-3.0)

**Build, run, and hot-reload Flutter iOS apps natively from Windows or Linux.**

No Mac. No Xcode. No WSL.

[Watch the demo](https://youtu.be/L8xhsSMJ8fU) • [Install](#installation) • [Quick start](#quick-start) • [Wi-Fi](#run-over-wi-fi) • [Commands](#command-reference) • [CI/CD](#cicd) • [IDE](#ide-integration) • [FAQ](#faq) • [Under the hood](#under-the-hood)

</div>

---

xcross reimplements the Flutter iOS build pipeline and the iOS 17+ CoreDevice launch protocol in pure Dart. It compiles your Flutter app with the official Swift and LLVM toolchains, signs it with your Apple ID or an App Store Connect API key, installs it on a physical iPhone, launches it, and gives you full hot reload - all from a Windows or Linux machine.

| Feature | Details |
|---|---|
| **Native Windows & Linux** | Runs directly on the host with official Swift and LLVM toolchains - no VM, no WSL, no macOS anywhere |
| **Hot reload & hot restart** | Full `r` / `R` workflow on a real iPhone over an iOS 17+ RSD tunnel |
| **Native signing & install** | Apple ID (free account works) or App Store Connect API key; signing runs in-process |
| **USB and Wi-Fi devices** | Pair wirelessly over a trusted USB connection, or directly from Paired Devices on iOS 27+ |
| **SwiftPM plugins** | Swift Package Manager iOS plugins compile on both Windows and Linux |
| **IDE debugging** | One command sets up VS Code (F5, breakpoints, DevTools) or JetBrains IDEs via DAP |
| **Direct build pipeline** | `frontend_server` → `clang` → `ld64.lld` → `.app` / `.ipa` - no Xcode build system involved |

> [!IMPORTANT]
> xcross builds Flutter iOS apps for a device in all three modes, on Linux, Windows and macOS: **debug (JIT)** with hot reload, and **profile/release (AOT)** since 2.0.3 (`xcross flutter build --release --ipa`, `xcross flutter run --release`). The Simulator target is debug-only, because Flutter's own simulator engines are JIT in every mode (`flutter build ios --simulator --release` is refused on a Mac too). Launching with xcross requires **iOS 17 or later** on the device.

## Requirements

Both platforms need the same five ingredients:

| Requirement | Purpose |
|---|---|
| [Flutter](https://flutter.dev) | Your app's SDK; xcross reuses its engine artifacts |
| [Swift toolchain](https://www.swift.org/install/) 6.4 or newer (on macOS, the Swift paired with your Xcode) | Compiles SwiftPM plugins and runner glue code |
| [LLVM](https://releases.llvm.org/) (`clang`, `clang++`, `llvm-ar`, `ld64.lld` on `PATH`) | Compiles and links the iOS Mach-O binaries |
| Python 3 + [`pymobiledevice3`](https://github.com/doronz88/pymobiledevice3) (installed by `xcross setup`, or set `tools: pymobiledevice3:` in the config) | Device communication and the iOS 17+ RSD tunnel |
| A complete `Xcode.xip` ([xcodereleases.com](https://xcodereleases.com/)) | Processed **once** by `xcross sdk install` into a private Darwin Swift SDK |

> [!IMPORTANT]
> **Have a Swift toolchain before running `xcross sdk install`.** xcross itself never installs Swift. The `xcross setup` scripts may offer to install it through the host's toolchain manager (such as swiftly), but only after you confirm. Otherwise install it yourself first.
>
> `xcross sdk install` patches the Darwin SDK with the *selected* Swift toolchain's clang headers and records which toolchain that was. The resulting SDK is only usable by that toolchain, so changing Swift afterwards (`swiftly use`, `mise use`, a distro upgrade) means re-running `xcross sdk install`. Pick your Swift version first and stay on it.
>

> [!NOTE]
> Download the Xcode archive from [xcodereleases.com](https://xcodereleases.com/) (requires an Apple ID). It is only used as SDK *input* - neither Xcode nor macOS is ever installed or executed. xcross extracts the iOS SDK and frameworks from the archive with its own pure-Dart xar/pbzx/cpio readers. Don't redistribute the extracted Apple SDK.

## Installation

Both installers download the latest release, install it, **add xcross to your `PATH`**, verify the binary, and print any missing prerequisites with install hints.

### Windows (native)

1. One-line install (PowerShell). It picks the native x64 or ARM64 build, even when run from an emulated x64 PowerShell on Windows on ARM:

   ```powershell
   irm https://raw.githubusercontent.com/arxdeus/xcross/main/install.ps1 | iex
   ```

2. Install [Flutter](https://docs.flutter.dev/get-started/install/windows), then let xcross install everything else:

   ```powershell
   xcross setup
   ```

   This runs the setup script for your package manager (see [Host setup scripts](#host-setup-scripts)): [`winget.ps1`](setup/winget.ps1), [`scoop.ps1`](setup/scoop.ps1), or [`choco.ps1`](setup/choco.ps1). If several are installed, xcross asks which one to use. If none is, it runs the fallback [`direct.ps1`](setup/direct.ps1), which downloads the vendor installers itself. Pick one explicitly with `xcross setup --manager winget|scoop|choco|direct`. xcross first prints the script's name, source URL, and SHA-256 and waits for `y`. The script then asks before each package: Visual Studio Build Tools (MSVC + Windows SDK, which Swift links against), Swift, LLVM (its `bin` goes on your `PATH`), and Python 3. Then it installs `pymobiledevice3`. Installers that need elevation raise their own UAC prompt. `xcross setup --yes` accepts every prompt.

   | | `winget.ps1` | `scoop.ps1` | `choco.ps1` | `direct.ps1` |
   |---|---|---|---|---|
   | VS Build Tools | `Microsoft.VisualStudio.2022.BuildTools` | vendor installer¹ | `visualstudio2022buildtools` | vendor installer¹ |
   | Swift | `Swift.Toolchain` | `main/swift` | vendor installer¹ | vendor installer¹ |
   | LLVM | `LLVM.LLVM` | `main/llvm` | `llvm` | GitHub release² |
   | Python | `Python.Python.3.13` | `main/python` | `python313` | python.org² |

   ¹ Scoop's official buckets have no Build Tools, and Chocolatey has no Swift package. For those, the script downloads `aka.ms/vs/17/release/vs_BuildTools.exe` or the latest release from `download.swift.org` and runs it only with a valid Authenticode signature from Microsoft or Apple. ² The installer must also match the SHA-256 that GitHub or python.org publishes (and, for Python, the Python Software Foundation signature). `XCROSS_SWIFT_VERSION`, `XCROSS_LLVM_VERSION`, and `XCROSS_PYTHON_VERSION`, with optional `*_SHA256`, pin versions for `direct.ps1`. Chocolatey needs an Administrator PowerShell. Scoop expects a normal one.

3. Open a new terminal so the new `PATH` applies, then build the Darwin SDK:

   ```powershell
   xcross sdk install C:\Downloads\Xcode.xip   # once, takes a while
   ```

   The SDK is tied to the Swift active here, so re-run `xcross sdk install` if you later switch Swift versions.

### Linux

1. One-line install:

   ```sh
   curl -fsSL https://raw.githubusercontent.com/arxdeus/xcross/main/install.sh | sh
   ```

2. Install the Swift toolchain ([swiftly](https://www.swift.org/install/linux/) is the easiest route; `xcross setup` in the next step also offers it, after asking):

   ```sh
   curl -O "https://download.swift.org/swiftly/linux/swiftly-$(uname -m).tar.gz"
   tar zxf "swiftly-$(uname -m).tar.gz" && ./swiftly init --quiet-shell-followup
   . "${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}/env.sh"
   swift --version   # must work before the next step
   ```


3. Let xcross install its distro dependencies and `pymobiledevice3` (via `pipx`), and build the Darwin SDK:

   ```sh
   xcross setup
   xcross sdk install ~/Downloads/Xcode.xip   # once, takes a while
   ```

   `xcross setup` runs [`apt.sh`](setup/apt.sh), [`dnf.sh`](setup/dnf.sh), or [`pacman.sh`](setup/pacman.sh), whichever matches your package manager (it asks when several do; `--manager apt|dnf|pacman` picks one). Besides clang 20+, lld (`ld64.lld` 19+; apt.llvm.org on older Debian/Ubuntu, offered after asking) and llvm, it installs `usbmuxd`, `usbutils`, and `libimobiledevice` for USB device access and diagnostics. `pymobiledevice3` goes into its own `pipx` venv, and `pipx ensurepath` puts `~/.local/bin` on your `PATH` - open a new shell for that to take effect.

   The SDK is tied to the Swift you had active here. If you later switch Swift versions, re-run `xcross sdk install`.

   The scripts also offer Swift through swiftly if it is missing. You can read and run one directly (`sh setup/apt.sh`). Before any third-party installer (apt.llvm.org's `llvm.sh`, swiftly) runs, they print its name and URL and wait for `y`.

### macOS

Install [Homebrew](https://brew.sh) and Xcode or the Command Line Tools (`xcode-select --install`), then run `xcross setup`. It runs [`brew.sh`](setup/brew.sh): `brew install lld llvm`, Swift through swiftly if no toolchain is found, and `pymobiledevice3` via `pipx`. The `lld` and `llvm` formulae are keg-only, so the script reports their `bin` directories back. xcross records them under `toolchains.llvm` if you have a config, and otherwise prints them for you to put on `PATH`. xcross does not search Homebrew paths itself: if you install LLVM another way, put its `bin` on `PATH` or add it to `toolchains.llvm`.

### Host setup scripts

`xcross setup` contains no package-manager logic. It downloads a manifest (network required; the binary does not embed it), [`setup/managers.yaml`](setup/managers.yaml), picks a script for the current host, shows its name, source, and SHA-256, asks for `y`, and runs it.

```yaml
managers:
  - name: brew          # value for `xcross setup --manager`
    hosts: [macos]      # macos, linux and/or windows
    detect: [brew]      # all must be on PATH; omit for "always available"
    script: brew.sh     # path or URL, relative to the manifest
  - name: direct
    hosts: [windows]
    fallback: true      # offered only when no other entry of this host is available
    script: direct.ps1
  - name: nix           # example of a custom entry
    hosts: [linux, macos]
    detect: [nix]
    script: nix.py
    interpreter: [python3, -u]
```

Entries are tried in order. One available entry runs directly, several make xcross ask (or pass `--manager <name>`), and fallbacks are used only when nothing else matches. `--yes` skips xcross's prompt and sets `XCROSS_SETUP_ASSUME_YES=1`, which the scripts honour for their own prompts. By default `.sh` scripts run with `/bin/sh` and `.ps1` with `powershell -NoProfile -ExecutionPolicy Bypass -File`. For any other script type, set `interpreter` on the entry (see below).

To use your own manifest, set `setup_managers:` in your config to its absolute path or HTTP(S) URL (see [Configuration](#configuration)). In a remote manifest, `script` must be a URL or a path relative to the manifest. Remote manifests and scripts are cached by content hash. `xcross update` and `xcross setup --refresh-script` refresh them without running anything.

**Reporting tool locations.** xcross sets `XCROSS_SETUP_RESULT` to a file path. A script may append `key=value` lines, which xcross merges into the `toolchains` section of your existing config. xcross never creates a config for them, because a config makes it resolve Flutter only from `roots.flutterSdk`, `FLUTTER_ROOT` or `tools.flutter`. Without one, it prints the directories so you can put them on `PATH`:

| Line | Meaning |
|---|---|
| `llvm=<dir>` | a directory holding `clang`, `clang++`, `llvm-ar` or `ld64.lld`; repeatable |
| `swift=<dir>` | the `bin` directory of the Swift toolchain |

Write these only when `XCROSS_SETUP_RESULT` is set and non-empty, and only for tools that may not be on `PATH` (keg-only Homebrew formulae, a fresh swiftly install, a custom LLVM install root).

**Adding a package manager** takes no Dart changes: write `setup/<name>.sh` (or `.ps1`) following an existing script (`-y`/`--yes`, `XCROSS_SETUP_ASSUME_YES`, confirm before any remote code, refuse to run under `sudo` when it installs into your home directory, a non-zero exit with a summary when something is missing, `XCROSS_SETUP_RESULT` lines for off-`PATH` tools), then add an entry to `setup/managers.yaml`. A script in another language needs an `interpreter` on its entry: a non-empty YAML list whose first item is the command (looked up on `PATH` unless absolute) and the rest its arguments. xcross appends the script path last, so `interpreter: [python3, -u]` runs `python3 -u <script>`. Without it, only `.sh` and `.ps1` scripts run; any other extension fails before the prompt. A single script set with `setup:` in the config always uses the extension default. A script must install clang/clang++ 20+, `llvm-ar`, `ld64.lld` 19+ and `pymobiledevice3` (users with their own install can set `tools: pymobiledevice3:` in the config instead), and should offer Swift when it is missing.

### NixOS / Nix

The repository is a flake that provides xcross, Swift, LLVM, and `pymobiledevice3`, plus `lib.mkXcrossShell` for project shells with a default configuration. Skip the installer and `xcross setup`. See [docs/nixos.md](docs/nixos.md).

### Verifying a release

Every release archive is built by [`release.yml`](.github/workflows/release.yml) and signed with a [SLSA build provenance attestation](https://docs.github.com/actions/security-for-github-actions/using-artifact-attestations) that binds the archive's digest to the commit it was built from. The release job refuses to publish an artifact whose provenance does not match, so a bundle produced outside this repository can never reach the release page.

To check an archive yourself with the [`gh`](https://cli.github.com) CLI (each archive has a `.sha256` sidecar, and `SHA256SUMS.txt` lists them all, for plain integrity checks):

```sh
gh attestation verify xcross-linux-x64.tar.gz \
  --repo arxdeus/xcross \
  --signer-workflow arxdeus/xcross/.github/workflows/release.yml \
  --source-digest <commit-sha-from-the-release-notes>
```

### Updating

```sh
xcross --version          # what you are running
xcross update --check     # what the latest release is
xcross update             # download, verify, and swap it in
```

`xcross update` downloads the release archive for your platform, verifies it against the release's `SHA256SUMS.txt` before touching anything, and replaces the installed `bin/` and `lib/` files in place. A checksum that does not match aborts the update, and a failure part-way through restores the previous version. On Linux a system-wide install (`/usr/local/...`) prompts for `sudo`; on Windows a machine-wide install needs an Administrator terminal.

Other commands print a one-line hint when a newer release exists. That hint comes from a cache refreshed at most once a day, so it costs no time on the command you actually ran. Set `XCROSS_NO_UPDATE_CHECK=1` to turn it off; it is already off in CI, for non-interactive output, and for builds from source.

Use `xcross update --ref <ref>` to target a specific git ref. `<ref>` may be a released tag, a branch name, a full 40-character commit SHA, or a full ref such as `refs/tags/1.2.0` or `refs/heads/main`.

```sh
xcross update --ref 1.2.0                    # install verified assets from release tag 1.2.0
xcross update --ref main                     # build and install from the main branch tip
xcross update --ref 85e325fb487cc816c9839bf64439f65771c92f62  # build and install from a specific commit
xcross update --check --ref refs/heads/main  # report ref kind + commit, do not install
```

If a tag and branch share the same short name, the exact tag wins. Tag refs install the existing verified release assets for that version. Branch and commit refs clone the official `arxdeus/xcross` repository into temporary storage, fetch the exact commit, run local `dart pub get` and the shared `tool/build_xcross.dart` wrapper, install the resulting bundle with the same atomic swap and rollback path as release updates, and delete the temporary checkout whether the install succeeds or fails.

A source-ref install reports the normalized ref, for example `xcross main (unreleased build)`. Running `xcross update` from any unreleased build always returns to the latest official release.

Source refs require both `git` and `dart` on `PATH`. `xcross update --check --ref <ref>` resolves the ref first, then reports its kind and commit without installing anything. Use `--force` to reinstall the current release when you are updating without `--ref`.

## Authentication

xcross talks to Apple's Developer Services directly. Two options:

|  | Apple ID | App Store Connect API key |
| --- | --- | --- |
| Apple account needed | free account works | paid Developer Program |
| Interactive login | password + 2FA once | none, good for CI |
| Protocol | the one Xcode speaks, undocumented | official and documented |
| Build, sign, install, run | yes | yes |
| **App Groups** (share extensions) | **created and attached automatically** | cannot be created; use one you attached yourself, see [app extensions](docs/app-extensions.md#app-store-connect-api-keys) |

The App Groups row is the only functional difference, and it is Apple's doing
rather than xcross's: the public App Store Connect API has no App Groups
resource at all, while the older protocol Xcode itself uses does. It only
matters if your app ships a share or action extension that hands data back to
the app.

### Apple ID (free account works)

```sh
xcross auth --apple-id you@example.com
```

The command prompts for your password and 2FA code, then stores **only** the resulting Developer Services session - never your password.

> [!WARNING]
> Do not use your primary Apple ID. xcross signs in through a non-standard path for non-macOS systems, and Apple may treat that as unusual activity: an account used with xcross can end up locked, and an appeal may not reinstate it. Creating a throwaway Apple ID takes a minute and a free account is all you need, which keeps that a minor inconvenience rather than losing your purchases, iCloud data, and devices.

Apple's GrandSlam login expects **Mac**-matching machine attestation (anisette).
By default `xcross auth` uses a remote [Omnisette](https://github.com/SideStore/omnisette-server)
**v3** server (`https://mac-ani.jkcoxson.com`) that synthesizes those headers:

```sh
xcross auth --apple-id you@example.com
# override the default server:
xcross auth --apple-id you@example.com --anisette-url https://example.test
# or:
XCROSS_ANISETTE_URL=https://example.test xcross auth --apple-id you@example.com
```

Pick any Mac Omnisette server from the
[public list](https://xcross.sh/docs/authentication/#remote-anisette), or
[self-host](https://github.com/SideStore/omnisette-server). The URL is stored
with the session so later signing keeps using it; set `XCROSS_ANISETTE_URL`
again to point at a different server.

> [!WARNING]
> A public Omnisette server is a third party: the operator sees your IP and
> login/signing traffic and holds the device identity your account is attested
> against. Prefer a self-hosted server, and use a secondary Apple ID.

### App Store Connect API key

```sh
xcross auth --issuer-id <uuid> --key-id <id> --private-key /path/to/AuthKey.p8
```

Non-interactive, so this is the one to use on CI. It provisions everything
except App Groups, which Apple's public API cannot manage at all. If your app
has a share extension, attach the group to your App IDs once (in Xcode or at
developer.apple.com) and point xcross at it:

```sh
XCROSS_APP_GROUP=group.com.example.Shared xcross flutter run
```

See [iOS app extensions](docs/app-extensions.md) for the details.

### TestFlight and App Store

Distribution uses the team's real bundle id and a separate Apple Distribution identity:

```sh
xcross flutter build --release --ipa --export-method app-store --build-number 42
xcross upload build/xcross-ios/Runner.ipa
```

Sign in with the API key for the team that owns the app first. An App Store Connect app record must already exist. Import an existing certificate and private key with `xcross auth --import-distribution identity.pem`, or let the first build issue one. xcross never revokes distribution certificates. Save the identity for CI so every fresh runner reuses it. See [Distribution](docs/distribution.md), including the current live-validation limitations.

### Working offline

Apple is only needed to provision: the first run of an app on a device, or
when something about it changes. After that, `xcross flutter run` keeps working
without a network. When Apple cannot be reached (or the saved Apple ID session
has expired), xcross signs with the certificate and provisioning profile the
last online run cached, prints a warning, and installs as usual.

```sh
XCROSS_OFFLINE=1 xcross flutter run   # skip Apple entirely, even when online
```

Offline signing still needs, for that app and device:

- one earlier online run, so a profile is cached;
- a profile that lists the device and has not expired (free accounts: 7 days);
- no new extension, capability, or App Group since then.

If any of those is missing, xcross says which and asks you to reconnect once.

### Sign out

```sh
xcross auth clean
```

Deletes the saved App Store Connect key, the Apple ID session and its machine attestation state, and every certificate, private key, and provisioning profile xcross minted. It also removes ADI libraries left over from older xcross versions.

## Quick start

```sh
# 1. One-time machine setup (see Installation above)
#    Swift must already be installed: xcross does not install it, and both
#    commands below refuse to run without it.
xcross setup
xcross sdk install ~/Downloads/Xcode.xip
xcross auth --apple-id you@example.com

# 2. Check build and run requirements without changing anything
cd my_flutter_app
xcross flutter doctor

# 3. Once per device reconnect: mount DDI + start the RSD tunnel
#    (Administrator PowerShell on Windows; root on Linux)
xcross tunnel

# 4. Build, sign, install, launch, hot-reload
xcross flutter run

# 5. Optional: wire up your IDE
xcross ide vscode      # or: xcross ide idea
```

While the app is running:

| Key | Action |
|---|---|
| `r` | Hot reload |
| `R` | Hot restart |
| `q` / `Ctrl-C` / `Ctrl-D` | Quit |

With multiple iPhones connected, an interactive terminal shows a numbered device picker; pass `-u <UDID>` for CI or piped runs.

`xcross flutter doctor` and `xcross compose doctor` are read-only: each checks only what its own framework needs (the project, the toolchain its build drives, and the Darwin SDK), plus the shared deployment requirements (device tooling, authentication, and connected iOS versions), without building, installing, or launching. Results are grouped into sections, each headed by its worst status. Missing project or device context is a warning; failed requirements return a nonzero exit code.

## Run over Wi-Fi

Prepare the wireless pairing and RSD tunnel first:

```sh
xcross tunnel --wifi
```

The command automatically follows this order:

1. **USB connected:** pairs RemotePairing through the iPhone's trusted lockdown connection, enables Wi-Fi connections, opens the RSD tunnel, and mounts the Developer Disk Image. Unplug USB when it reports that the device is ready.
2. **No USB, saved pairing available:** tries to reconnect to the saved wireless device.
3. **Saved device does not reconnect:** starts a fresh, suffixed `remote pair-host` advertisement so iOS does not reuse the stale entry.
4. **No USB and no saved pairing:** starts `remote pair-host` immediately.

Then run the app over Wi-Fi:

```sh
xcross flutter run --wifi
```

Device-initiated pairing without USB requires **iOS 27 or later**. When prompted, open **Settings > Privacy and Security > Developer Mode > Paired Devices > Other Devices**, tap the exact `xcross-...` name printed in the terminal, and enter the six-digit code. On iOS 17 through 26, connect USB once and run `xcross tunnel --wifi` to create the wireless pairing through lockdown.

Keep the iPhone unlocked and on the same local subnet during setup. Wireless discovery uses mDNS on UDP port 5353, so guest-network isolation, VPN routing, firewalls, NAT, and unbridged VM or WSL networking can block it. For diagnostics, put the verbose flag at the end:

```sh
xcross tunnel --wifi -v
```

Without an explicit transport flag, `xcross flutter run` prefers a locally attached USB device and falls back to Wi-Fi when no USB device is available. Use `--wifi` or `--usb` to force one transport.

See the full [Wi-Fi setup and troubleshooting guide](https://xcross.sh/docs/wireless).

## Configuration

By default xcross takes the world as it finds it: whatever is on `PATH`. One optional YAML file changes that. Declare where Swift, LLVM, Flutter, and the SDK actually live, and every command - plus every process it spawns, including IDE launches - is rebuilt around that declaration before anything compiles.

It is read from `XCROSS_CONFIG`, else `config.yaml`/`config.yml` under the platform xcross config directory. Configured executables win and must be real executable paths; everything unspecified (`git`, device utilities, system commands) still resolves through the invoking `PATH`. `environment.PATH` prepends its entries to that inherited `PATH` for child processes. No file means nothing changes.

```yaml
toolchains:
  swift: /absolute/swift/bin
  llvm:
    - /absolute/clang/bin
    - /absolute/lld/bin
    - /absolute/llvm/bin
roots:
  darwinSdk: /absolute/path/to/xcross-darwin.artifactbundle
  flutterSdk: /absolute/path/to/flutter
  xcross: /absolute/path/to/xcross
  javaHome: /absolute/path/to/jdk
  konanData: /absolute/path/to/konan-data
environment:
  PATH:
    - /absolute/toolchain/bin
setup_managers: /absolute/path/to/managers.yaml
```

Edit it with `xcross config`, inspect it with `xcross config show`, prove it with `xcross config validate`. Validate also warns when an `environment.PATH` entry puts a `clang`, `clang++` or `ld64.lld` ahead of the one `xcross flutter doctor` selects.

`setup_managers` (an absolute path or HTTP(S) URL) replaces the default [setup manifest](#host-setup-scripts), which is fetched from this repository at the release's tag. `setup` (a single script path or URL) still works and wins over the manifest. Before running anything, xcross prints the script's name, source, and SHA-256 and asks for confirmation. Pass `--yes` to skip the prompt, which is required when there is no terminal. Remote scripts are cached by content hash, and `xcross update` refreshes them.

**Per-project Flutter SDK.** xcross does not detect FVM or puro. Pin the SDK in `xcross_project.yaml` (or under `xcross:` in `pubspec.yaml`); relative paths resolve against the project and symlinks are followed:

```yaml
roots:
  flutterSdk: .fvm/flutter_sdk   # puro: an absolute path such as /home/me/.puro/envs/stable/flutter
```

**Full reference: [xcross.sh/docs/configuration](https://xcross.sh/docs/configuration)** - every key, discovery order, variable expansion, and the runtime overlay.

## Command reference

| Command | Description |
|---|---|
| `xcross setup` | Install host dependencies (LLVM, Swift, `pymobiledevice3`) by running the host's script from [`setup/managers.yaml`](#host-setup-scripts) after showing its name, URL, and SHA-256 and asking first. `--manager <name>` picks the script, `--yes` skips the prompts |
| `xcross config` | Interactively create or edit executable overrides, Swift/LLVM toolchain directories, roots, and child-environment paths |
| `xcross config show` / `validate` | Print the selected YAML configuration or validate all configured paths, warning when `environment.PATH` shadows the selected `clang`, `clang++` or `ld64.lld` |
| `xcross sdk install <Xcode.xip>` | Extract a private Darwin Swift SDK from an Xcode archive, patched against the Swift toolchain currently on `PATH` |
| `xcross sdk clean` | Remove the installed Darwin Swift SDK and any leftover backup or staging copies |
| `xcross flutter precache [--mode debug\|profile\|release\|all]` | Download the iOS engine artifacts and, for profile and release, the iOS AOT compiler for the current Flutter SDK, so CI images and offline machines build without the network |
| `xcross cache prune [--dry-run] [--older-than <days>]` | Remove cached Flutter engine artifacts and AOT compilers for engines no discoverable Flutter SDK uses and that went unused for `--older-than` days (default 30) |
| `xcross auth` | Save Apple ID or App Store Connect credentials |
| `xcross upload <ipa>` | Upload an App Store-signed IPA to App Store Connect and wait for processing, using the saved API key |
| `xcross auth clean` | Delete saved credentials, sessions, and signing material |
| `xcross tunnel` | Mount the Developer Disk Image + start the iOS 17+ RSD tunnel over USB |
| `xcross tunnel --wifi` | Prepare wireless pairing, reconnect or advertise pair-host, mount DDI, and open the Wi-Fi RSD tunnel |
| `xcross flutter run` | Build → sign → install → launch → hot reload |
| `xcross flutter install` | Build (default: `--release` AOT), sign, and install a standalone app on a connected device without launching a debugger or requiring `xcross tunnel` over USB. Pass `--app <path.app>` to sign and install an existing bundle |
| `xcross flutter build --release` | Build an ahead-of-time compiled `.app` or `.ipa` (also `--profile`). Unsigned by default; `--sign -d <device>` or `--sign -u <udid>` signs it with your `xcross auth` account and a development profile for that device |
| `xcross flutter doctor` | Read-only check of the Flutter project, Swift/LLVM iOS toolchain, Darwin SDK, authentication, and devices |
| `xcross compose setup` | Install Kotlin/Compose iOS cross-build helpers |
| `xcross compose doctor` | Read-only check of the Gradle project, Kotlin/Native, JDK 21+, Gradle, swiftc, clang, Darwin SDK, `ld64.lld`, authentication, and devices |
| `xcross compose build` | Build a KMP iOS framework or `.app` from the current Gradle project. Apps are unsigned unless `--sign -d <device>` or `--sign -u <udid>` is given |
| `xcross compose run -d <device>` | Build, sign, install, and launch a runnable KMP iOS app |
| `xcross compose run --watch` | Same, plus `r` to rebuild + reinstall + relaunch (Compose has no in-place reload) |
| `xcross flutter clean` | Clear this Flutter project's xcross native asset and SwiftPM build caches (device and simulator) |
| `xcross compose clean` | Clear this Compose project's xcross build output and Kotlin/Native caches (device and simulator) |
| `xcross flutter dap` | Run the Debug Adapter Protocol server (used by IDEs) |
| `xcross ide vscode` | Upsert `.vscode/*` for Run & Debug / Hot Reload |
| `xcross ide idea` | Write a JetBrains DAP run configuration (needs LSP4IJ) |
| `xcross update` | Update xcross to the latest release, verified against its checksums |
| `xcross completion` | Print a shell-completion script |

<details>
<summary><b><code>xcross flutter run</code> options</b></summary>

```text
-t, --target <path>          entrypoint (default: lib/main.dart)
-D, --dart-define k=v        repeatable
    --dart-define-from-file  .json / .env, repeatable
    --[no-]pub               run flutter pub get first (default: on)
    --build-name             CFBundleShortVersionString
    --build-number           CFBundleVersion
    --flavor                 flavor entrypoint selection
-i, --ipa                    package an .ipa instead of an .app
-d, --device-id              device id or name
-u, --udid                   device UDID; wins if both selectors are set
    --usb / --wifi           search USB-attached or wireless devices only
    --device-connection      attached | wireless | both
    --route
-a, --dart-entrypoint-args   repeatable
-v, --verbose
```
</details>

<details>
<summary><b><code>xcross flutter build</code> signing options</b></summary>

```text
    --sign                   sign with the xcross auth account and a development
                             profile for one device (default: unsigned)
-d, --device-id              connected device id or name to sign for
-u, --udid                   device UDID to sign for, need not be connected;
                             wins if both selectors are set
```

Without `-d` or `-u`, `--sign` uses the connected device. The development profile covers the team's registered devices. For TestFlight use `--release --ipa --export-method app-store` without a device selector. `--export-method ad-hoc` uses a distribution identity for direct installation on registered devices. See [Distribution](docs/distribution.md).
</details>

<details>
<summary><b><code>xcross flutter install</code> options</b></summary>

```text
    --release                ahead-of-time release build (default)
    --profile                ahead-of-time profile build
    --debug                  JIT debug build (requires a debugger to launch)
    --app <path>             sign and install an existing .app bundle without rebuilding
-d, --device-id              connected device id or name
-u, --udid                   target device UDID; wins if both selectors are set
    --usb / --wifi           search USB-attached or wireless devices only
    --device-connection      attached | wireless | both
-t, --target <path>          entrypoint (default: lib/main.dart)
-D, --dart-define k=v        repeatable
    --dart-define-from-file  .json / .env, repeatable
    --[no-]pub               run flutter pub get first (default: on)
    --build-name             CFBundleShortVersionString
    --build-number           CFBundleVersion
    --flavor                 flavor entrypoint selection
    --[no-]tree-shake-icons  tree shake icon fonts (default: on)
    --split-debug-info       write Dart debug symbols to a directory
    --obfuscate              obfuscate Dart symbol names
-v, --verbose
```

Over USB, `xcross flutter install` installs directly through `usbmuxd` and does not require `xcross tunnel`.
</details>

## Compose Multiplatform

`xcross compose` builds Kotlin Multiplatform iOS targets on Windows x64 and Linux x64 using the same private Darwin SDK, Swift, LLVM, and `xcross auth` signing flow as Flutter. Linux arm64 can run the CLI, but Compose iOS builds are limited by missing upstream Kotlin/Native host artifacts.

```sh
xcross setup
xcross sdk install /path/to/Xcode.xip
xcross compose setup
cd examples/compose_app        # or examples/kmp_swift_app
xcross compose doctor
xcross compose build
xcross compose run -d <device>
```

Projects with a Kotlin `ComposeUIViewController` entry or a SwiftUI `@main` host produce an `.app`. Framework-only KMP modules still build the iOS framework, but `xcross compose run` and `--ipa` are unavailable until the project has a runnable app entry. Physical-device launch requires iOS 17 or later.

### Choosing the app entry point

`xcross compose build` and `xcross compose run` take `--entry` to pick what the `.app` launches:

| `--entry` | Builds | When the entry is missing |
|---|---|---|
| `auto` (default) | The SwiftUI `@main` host in the [iOS app folder](#choosing-the-ios-app-folder) when there is one, otherwise the Kotlin `ComposeUIViewController` entry from `src/iosMain`, otherwise only the framework | Falls through to the next one |
| `swift` | The SwiftUI `@main` host, compiled with `swiftc` together with the host's Swift packages | Fails with `--entry swift: no SwiftUI @main App found` |
| `kotlin` | A generated Objective-C runner whose window shows the Kotlin entry, ignoring any Swift host | Fails with `--entry kotlin: no Kotlin ComposeUIViewController entry found` |

When a project has both, `auto` builds the SwiftUI host, as Xcode would, so its launch setup (`init()`, `@UIApplicationDelegateAdaptor`, SDK configuration) and Swift dependencies are kept. Use `--entry kotlin` to skip the host and launch the Compose screen directly. The generated runner links the Swift runtime too, so a KMP framework with Swift dependencies still links. It does not build the host's Swift packages or run the host's Swift code.

```sh
xcross compose build                   # auto: SwiftUI host if present
xcross compose build --entry kotlin    # generated runner around the Kotlin entry
xcross compose run -d <device> --entry swift
```

`--framework` takes precedence over `--entry`: it builds only the framework, whatever entry point the project has.

### Choosing the iOS app folder

The iOS app folder holds the SwiftUI host, the Xcode project whose Swift packages are built, `Info.plist`, `Configuration/Config.xcconfig`, entitlements and `Assets.xcassets`. xcross uses, in order:

1. `--ios-app-dir <path>` on `xcross compose build` or `run`
2. `ios_app_dir` in `xcross_project.yaml` (or under `xcross:` in `pubspec.yaml`), which `xcross compose doctor` also reads
3. `iosApp/` at the project root, otherwise a single `<dir>/iosApp/` one level down (such as `app/iosApp/` beside `app/shared/`)

A configured path is relative to the project root, or absolute, and may live outside it. A path that does not exist fails the build instead of falling back to another app.

```yaml
# xcross_project.yaml
ios_app_dir: mobile/ios
```

```sh
xcross compose build --ios-app-dir mobile/ios
```

<details>
<summary><b><code>xcross compose build</code> options</b></summary>

```text
    --configuration      debug | release (default: debug)
    --bundle-id          override CFBundleIdentifier
    --app-name           override the iOS product name
    --ipa                output an .ipa instead of an .app
    --framework          build only the Kotlin/Native framework
    --entry              auto | swift | kotlin (default: auto)
    --ios-app-dir        iOS app folder (default: ios_app_dir setting, then iosApp)
    --target-platform    iphone | simulator (default: iphone)
    --sign               sign the app for one device (default: unsigned)
-d, --device-id          connected device id or name to sign for
-u, --udid               device UDID to sign for; wins if both selectors are set
-v, --verbose            full Gradle, Kotlin/Native, and linker output
```
</details>

<details>
<summary><b><code>xcross compose run</code> options</b></summary>

```text
-d, --device-id            device id or name
-u, --udid                 device UDID
    --usb / --wifi         search USB-attached or wireless devices only
    --device-connection    attached | wireless | both (default: both)
    --bundle-id            override CFBundleIdentifier
-a, --app-argument         argument passed to the app, repeatable
    --entry                auto | swift | kotlin (default: auto)
    --ios-app-dir          iOS app folder (default: ios_app_dir setting, then iosApp)
    --watch                rebuild, reinstall, and relaunch on "r"
-v, --verbose
```
</details>

### SwiftUI host

A SwiftUI host can import the KMP framework, any module of the installed Darwin SDK (`SwiftUI`, `UIKit`, `CoreMotion`, `AVFoundation`, `MapKit`, ...), and the Swift packages its app target depends on in the iOS app folder's `*.xcodeproj`. xcross builds those packages (remote, local, with C targets, resources or binary targets) with the same SwiftPM engine it uses for Flutter plugins, respecting the versions pinned in Xcode's `Package.resolved`, and embeds them as Xcode does: one `XcrossHostPackages.framework` under `Frameworks/`, binary frameworks next to it, and resource bundles in the app root. Packages used only by test or extension targets are left out, and the app is built for the app target's `IPHONEOS_DEPLOYMENT_TARGET` when that is above 15.0. Projects without packages build exactly as before. CocoaPods are not supported. An import that neither the SDK nor a declared package provides fails the build with the importing `file:line`, always before the Kotlin compile. When the modules of every package are known up front (no packages, only local ones, or remote ones an earlier build already fetched, transitive dependencies included) this happens before any download, and `xcross compose doctor` reports it as a failure. A remote package not fetched yet can bring modules beyond its product names (product `FirebaseAnalytics` makes `FirebaseCore` importable, as in Xcode), so such an import is checked right after the packages are built, and doctor shows it as a warning. Wrap optional ones in `#if canImport(Module)`, or build just the framework with `xcross compose build --framework` and link it from your own host.

Two limits apply to host packages. The Xcode project is looked up only directly in the [iOS app folder](#choosing-the-ios-app-folder), so a project kept elsewhere contributes no packages unless `--ios-app-dir` or `ios_app_dir` points there. And packages are compiled in SwiftPM's debug configuration for every build configuration, as Flutter plugins are, so `--configuration release` optimizes the Kotlin code but not the packages.

The app's identity and settings come from the app target of that `*.xcodeproj`, layered as Xcode does for the build configuration (`Debug`, or `Release` with `--configuration release`): the project's xcconfig, the project's build settings, the target's xcconfig, then the target's build settings, with `$(inherited)`, `$(VAR)` and `${VAR}` resolved at each step. `Configuration/Config.xcconfig` is the lowest layer when the project does not reference it. xcross reads `PRODUCT_BUNDLE_IDENTIFIER`, `PRODUCT_NAME`, `MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`, `INFOPLIST_FILE`, `TARGETED_DEVICE_FAMILY` and the asset catalog settings there. A setting that expands to nothing, such as `${BUNDLE_ID}${TEAM_ID}` from an xcconfig that is not committed, counts as unset: the bundle id falls back to `com.example.<project>` with a warning, so pass `--bundle-id`. The files of the target's Copy Bundle Resources phase (fonts, JSON, sounds, `.lproj` folders, every asset catalog) are copied into the app. `Preview Content` (`DEVELOPMENT_ASSET_PATHS`) is left out, files missing on disk are skipped with one warning, and a storyboard without a compiled `.storyboardc` is skipped with a warning (a skipped launch storyboard falls back to `UILaunchScreen`). Script phases such as Gradle's `embedAndSignAppleFrameworkForXcode` are not run: xcross builds and links the KMP framework itself.

### Debugging and fast restart

Compose launches use native attached debugging to supervise the process after install. There is no Kotlin source DAP yet.

Compose has no in-place hot reload, and cannot have one the way Flutter does: Kotlin/Native compiles the app ahead of time to a Mach-O binary, and JetBrains' own [Compose Hot Reload](https://kotlinlang.org/docs/multiplatform/compose-hot-reload.html) works only on a JVM target, through JetBrains Runtime class redefinition. What xcross offers instead is a fast restart loop:

```bash
xcross compose run --watch   # press r to rebuild + reinstall + relaunch, q to quit
```

`r` rebuilds only when a watched source (`.kt`, `.kts`, `.toml`, `.properties`) actually changed, then reinstalls and relaunches while keeping the device, RSD tunnel, and console session warm. An unchanged `r` leaves the running app alone.

Rebuilds are dominated by the Kotlin/Native compile (~133s of a ~147s cycle on the Compose sample, since it is a whole-program AOT compile). xcross fingerprints the framework's inputs and compiler flags, so a build whose inputs did not change skips `konanc` entirely: **~145s → ~12s** on the sample.

## Flutter plugins

Swift Package Manager iOS plugins work on both Windows and Linux. Their native code is compiled against the extracted Darwin SDK into `Frameworks/libFlutterPluginsGenerated.dylib` and registered by the generated runner.

Swift runtime back-deployment libraries are embedded as Xcode's "Copy Swift Standard Libraries" step does, for Flutter plugins and Compose host packages alike: when the app or one of its frameworks links one through `@rpath` (such as `libswiftCompatibilitySpan.dylib`, which a package using `Span`, like swift-collections 1.2+, needs below iOS 26), it is copied from the Darwin SDK into `Frameworks/`. SDKs installed before this release do not carry these libraries, so the build warns instead: re-run `xcross sdk install` once.

Plugins that only ship a CocoaPods podspec are currently **skipped with a warning** - prefer plugin releases that include `ios/<package_name>/Package.swift`.

The Runner is also xcross's own (an Objective-C `FlutterAppDelegate` shim), so the project's `AppDelegate.swift` and `SceneDelegate.swift` are **not compiled**. Move native SDK setup into a SwiftPM plugin or initialize it from Dart (for example `firebase_core` initializes from Dart, and `GoogleService-Info.plist` is still copied as a resource).

## App icon, launch screen and entitlements

xcross reproduces Xcode's `actool` and `ibtool` steps in pure Dart, so a bundle built on Windows or Linux carries the same resources a native build does:

- **Asset catalogs**: the app target's `.xcassets` are compiled into `Assets.car` like `actool` does (LZFSE-compressed image renditions), so `UIImage(named:)`, `UIColor(named:)`, the app icon and the launch screen resolve exactly as on a Mac. Image, color and app icon sets are supported, including dark, tinted and light variants. Symbol, data, sprite atlas, `.launchimage`, AR, texture and sticker sets are skipped with a warning.
- **App icon**: the icon set named by `ASSETCATALOG_COMPILER_APPICON_NAME` (default `AppIcon`) goes into `Assets.car` together with the loose `AppIcon60x60@2x.png` / `AppIcon76x76@2x~ipad.png` and the `CFBundleIcons` / `CFBundleIcons~ipad` keys `actool` writes (every slot for deployment targets below iOS 11). Both the classic per-size sets and Xcode 14+ single 1024 px icons work, as do alternate icons (`ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`, `ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS`) and `NSAccentColorName` (`ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME`). `UIDeviceFamily` follows `TARGETED_DEVICE_FAMILY`, as in Xcode.
- **Launch screen**: `LaunchScreen.storyboard` is compiled into `Base.lproj/LaunchScreen.storyboardc` and `UILaunchStoryboardName` is kept, as `ibtool` leaves it. That covers Flutter's default template and similar storyboards (a solid background and at most one image view). A storyboard with more (labels, several images, custom classes) falls back to the iOS 14+ `UILaunchScreen` key with a build warning, so keep it simple or use a Flutter-side splash. A precompiled `.storyboardc` next to the storyboard is used as-is.
- **Entitlements**: the `CODE_SIGN_ENTITLEMENTS` file of the build configuration (such as `ios/Runner/Runner.entitlements`) is embedded in the ad-hoc signature of `Runner` on device builds, and extensions' own entitlements in theirs, so `xcross flutter build --ipa` keeps push and associated domains when re-signed with tools that preserve binary entitlements (Sideloadly, AltStore, zsign, fastlane `resign`). `xcross flutter run` and `xcross flutter build --sign` enable the matching App ID capabilities (Push Notifications, Associated Domains, Sign in with Apple, ...) before provisioning and signs with the declared values. Simulator builds leave them out, as the simulator refuses ad-hoc binaries with restricted entitlements.
- **Bundle metadata**: `PkgInfo`, the `DTXcode` / `DTXcodeBuild` / `DTSDKBuild` / `DTPlatformBuild` / `DTCompiler` keys (read from the installed SDK; re-run `xcross sdk install` once if your SDK predates this release so `DTXcode` can be filled in) and SwiftPM plugin resource bundles such as privacy manifests are written as Xcode does: each declared resource is copied from its source (a linked top-level resource such as SDWebImage's `PrivacyInfo.xcprivacy` becomes a real file, links nested in a copied directory stay links), only the bundles of targets linked into the app are embedded, and every bundle gets Xcode's `Info.plist` (`BNDL`, `<package identity>.<target>.resources`, the package's own `MinimumOSVersion`). Processed `.xib` resources are compiled to the same `.nib` `ibtool` writes (byte for byte for views, labels, buttons, image and stack views, constraints and the common fonts and color spaces, such as `google_mobile_ads`' native ad templates); a `.xib` using anything else is shipped as-is with a build warning. Package checkouts keep the repository's line endings even where Git's `core.autocrlf` is on, as on a Mac.

Free Apple ID accounts cannot use Push Notifications or Associated Domains (an Apple limitation), and a development profile carries `aps-environment=development`.

## App extensions

Share and action extensions are built, embedded under `PlugIns/`, signed with their own provisioning profiles and installed alongside the app, so plugins like [receive_sharing_intent](https://github.com/KasemJaffer/receive_sharing_intent) put your app in the iOS share sheet. No configuration needed.

Sharing data back to the app needs an App Group. Signed in with an Apple ID, xcross registers and attaches it for you. With an App Store Connect API key, Apple's public API cannot manage App Groups at all, so attach one yourself and pass `XCROSS_APP_GROUP`. See **[docs/app-extensions.md](docs/app-extensions.md)**.

## Bundle identity

The bundle id is read from the Flutter iOS project, using the same sources as Flutter's own tooling on non-macOS hosts:

1. A literal `CFBundleIdentifier` in `ios/Runner/Info.plist` (no `$(…)` variables), otherwise
2. the `PRODUCT_BUNDLE_IDENTIFIER` of the **application** target in `ios/Runner.xcodeproj/project.pbxproj`.

Step 2 reads the application target specifically: a project with app extensions declares several `PRODUCT_BUNDLE_IDENTIFIER`s, and the extension's often comes first in the file.

The packed `.app`'s `Info.plist` is always derived from `ios/Runner/Info.plist` when present. `$(MARKETING_VERSION)` and `$(CURRENT_PROJECT_VERSION)` are expanded from the application target's build settings, and embedded extensions inherit those versions, as iOS requires.

### App ID on device

On an app's first device build for your team, `xcross flutter run` and `xcross compose run` ask which App ID to register:

- **Prefixed** (`XCR-<TEAM>.com.example.app`, the default) never collides with another team that owns the same bundle id.
- **Original** (`com.example.app`) is what Sign in with Apple, push, passkeys and associated domains are bound to. If another team already owns it, xcross falls back to the prefixed id.

The answer is saved to the project so it can be committed: under `xcross:` in `pubspec.yaml` for Flutter, or in `xcross_project.yaml` for projects without a pubspec (Compose). If `xcross_project.yaml` exists, it is used even in a Flutter project.

```yaml
# pubspec.yaml
xcross:
  bundle_id: original # or prefixed
```

The order of precedence is: `XCROSS_BUNDLE_ID=original|prefixed` for a single run, then the saved `bundle_id`, then whichever App ID already exists on the team, and only then the question.

CI and IDE debug sessions cannot be asked, so they use the saved `bundle_id` from `xcross_project.yaml` or `pubspec.yaml`. Commit it after the first local run. Only when nothing is saved and the team has no App ID yet do they fall back to the prefixed id, and they save nothing.

## CI/CD

Official integrations build and sign on Linux and Windows CI runners: a [GitHub Action](action.yml), a [GitLab CI/CD component](ci/gitlab/README.md) and a [fastlane plugin](ci/fastlane/README.md). Each installs a verified xcross release and the toolchain, extracts the Darwin SDK from your Xcode `.xip` once and caches it, signs in with an App Store Connect API key and runs the build.

```yaml
- uses: subosito/flutter-action@v2
- id: xcross
  uses: arxdeus/xcross@v2
  with:
    xcode-xip: ${{ secrets.XCODE_XIP_URL }}
    sign: true
    udid: ${{ vars.TEST_DEVICE_UDID }}
    app-store-connect-key-id: ${{ secrets.ASC_KEY_ID }}
    app-store-connect-issuer-id: ${{ secrets.ASC_ISSUER_ID }}
    app-store-connect-private-key: ${{ secrets.ASC_PRIVATE_KEY }}
    signing-state: ${{ secrets.XCROSS_SIGNING_STATE }}
- uses: actions/upload-artifact@v4
  with:
    name: ios
    path: ${{ steps.xcross.outputs.ipa-path }}
```

Signed CI builds use development profiles, so they install on your team's registered devices. Save your signing identity once so CI never issues a new certificate per run. See the [CI/CD guide](docs/ci.md).

## IDE integration

### VS Code

```sh
xcross ide vscode
```

Writes the DAP shim and upserts an xcross launch entry + DAP settings into `.vscode/`. Press **F5** to build, sign, install, and launch. Hot Reload / Restart buttons drive the same `r`/`R` commands as the CLI, and DevTools attaches to the same VM Service connection.

- Works in VS Code forks with the Dart-Code extension installed.
- The xcross launch config sets `"env": { "XCROSS": "true" }`; other Flutter launch configs in the workspace keep working - sessions without that marker are handed to Flutter's own debug adapter.
- For multiple iPhones, set `"args": ["--udid", "<UDID>"]` on the xcross entry; re-running the command preserves those args.
- Existing `launch.json` / `settings.json` are merged in place (xcross keys upserted, everything else kept). A second run is a no-op when already current.
- Run the *installed* `xcross`; the generated DAP shim records that binary's path.

### JetBrains IDEA / Android Studio

```sh
xcross ide idea
```

Writes `.run/xcross_ios_device.run.xml` - a shared [LSP4IJ](https://plugins.jetbrains.com/plugin/23257-lsp4ij) Debug Adapter Protocol run configuration that starts `xcross flutter dap` over stdio.

- Install the LSP4IJ plugin, then Debug **xcross: iOS device** (don't use Flutter's Run button - it still calls `flutter run`).
- Breakpoints and stepping use the DAP/VM Service path; Restart maps to hot restart. Console `r`/`R` still work.
- An existing `.run/xcross_ios_device.run.xml` is never overwritten.

## FAQ

<details>
<summary><b>How does it build release/AOT?</b></summary>

Flutter publishes its iOS AOT compiler (`gen_snapshot`) for macOS only. On macOS xcross uses that compiler. On Linux and Windows it downloads the compiler [xcross_gen_snapshot](https://github.com/arxdeus/xcross_gen_snapshot) builds in GitHub Actions for each Flutter release, from the Dart revision that release pins. Each published compiler produced output byte-identical to Flutter's own on the reference app before it was released. xcross checks the engine revision and both digests before it uses a download. To use a compiler of your own, set `ios_gen_snapshot` in the xcross config.

AOT covers device builds only. In every `Flutter.xcframework` Flutter ships, the simulator slice is a JIT engine, even under `ios-release/`, so a release or profile Simulator app cannot exist (Flutter refuses `flutter build ios --simulator --release` too). Build the Simulator target with `--debug`.

A downloaded compiler is cached per engine revision. Once a day a build checks the release again (a few seconds at most, and never failing offline), so a compiler xcross_gen_snapshot republishes for the same Flutter version replaces the cached one. `xcross flutter doctor` reports for profile and release whether a compiler is shipped, cached, pinned, published, or missing. `xcross flutter precache` fetches it ahead of time. `xcross cache prune` removes engine artifacts and compilers left behind by Flutter versions you no longer use; Kotlin/Native in `~/.konan` is shared with Gradle and never pruned. A release manifest written for a newer xcross asks you to run `xcross update`.

On Windows, output byte-identical to a macOS build needs an LF checkout of the Flutter SDK (`git config --global core.autocrlf false` before cloning). A CRLF checkout still produces working snapshots, but not byte-identical ones, because the source offsets they record shift.
</details>

<details>
<summary><b>What does <code>xcross tunnel</code> do, and why does it need elevation?</b></summary>

It mounts the Developer Disk Image and starts the `pymobiledevice3` RSD tunnel - the encrypted QUIC/TUN tunnel iOS 17+ requires for developer services. Creating the TUN interface needs an Administrator PowerShell on Windows or root on Linux. Run it once per device reconnect.
</details>

<details>
<summary><b>How does <code>--wifi</code> (wireless run) work?</b></summary>

Wireless devices are discovered and reached through `pymobiledevice3 remote tunneld`, which finds the phone over mDNS (RemotePairing) and builds the RSD tunnel - usbmuxd is not involved, since the open-source usbmuxd on Linux and Windows never sees network devices. Requirements: iOS 17+, Developer Mode enabled, a one-time pairing with the host, and the phone unlocked on the same subnet (mDNS/UDP 5353 does not cross NAT - use bridged networking in a VM). `xcross tunnel --wifi` does the whole wireless setup with no cable: it advertises this host for device-initiated pairing (iOS 27+; the phone lists it as `xcross-<hostname>` under Settings > Privacy and Security > Developer Mode > Paired Devices > Other Devices and the 6-digit code prints in the terminal), builds the tunnel, and mounts the DDI through it. `xcross flutter run --wifi` also sets pairing up itself when needed (over the cable when USB is attached, via the same advertisement when not) and starts tunneld on demand; the tunnel needs root/Administrator for the TUN interface.
</details>

<details>
<summary><b>Does it support Compose Multiplatform?</b></summary>

Yes. Use `xcross compose setup`, then `xcross compose build` or `xcross compose run -d <device>` from a KMP project. Windows x64 and Linux x64 are supported; Linux arm64 is blocked by upstream Kotlin/Native host artifacts.
</details>

<details>
<summary><b>Is my Apple password stored anywhere?</b></summary>

No. `xcross auth` performs the login handshake locally and persists only the resulting Developer Services session token.
</details>

<details>
<summary><b>Why does an App Store Connect API key have fewer capabilities than an Apple ID?</b></summary>

Only for App Groups, and the cause is Apple's. The public App Store Connect API has no App Groups resource at all: its OpenAPI specification declares 966 paths and none of them mentions one, so a key cannot create a group or attach it to an App ID. The older protocol Xcode itself speaks does expose them, and that is what an Apple ID session uses.

So the documented, officially supported credential is the less capable one here, and the undocumented path is the complete one, with the stability caveat that implies.

It only matters if your app ships a share or action extension. A key still issues profiles that carry a group attached by other means, so attach one once in Xcode or at developer.apple.com and pass `XCROSS_APP_GROUP=group.your.id`. Everything else works identically. See [docs/app-extensions.md](docs/app-extensions.md).
</details>

<details>
<summary><b>Builds fail with "this SDK is not supported by the compiler"</b></summary>

`xcross sdk install` patches the Darwin SDK against the Swift toolchain that was selected at the time, and the SDK's Swift module interfaces can only be compiled by that toolchain. Changing the active Swift afterwards (`swiftly use`, `mise use`, or a distro upgrade) invalidates the pairing, and Swift then reports the mismatch once per importing source file:

```
error: failed to build module 'UIKit'; this SDK is not supported by the compiler
(the SDK is built with 'Apple Swift version 6.3.2 …', while this compiler is
'Swift version 6.3.2 (swift-6.3.2-RELEASE)'). Please select a toolchain which
matches the SDK.
```

xcross records the toolchain each SDK was installed with and stops the build with this explanation before Swift gets there. Either select the Swift toolchain the SDK was installed with, or reinstall the SDK against the current one:

```sh
xcross sdk install ~/Downloads/Xcode.xip
```

Note that the two versions in Swift's own message can look identical: the mismatch is between compiler *builds* (an Apple/vendor build vs a swift.org release), not just version numbers.
</details>

---

## Under the hood

xcross does not wrap or patch `flutter build ios`, which refuses to run off-macOS. Instead, it re-implements the parts of Flutter's toolchain that matter for a device build (debug JIT, profile and release AOT), using the same engine artifacts, the same compilers, and the same device protocols the official tooling uses.

```text
xcross flutter run / build
   ├─ FlutterPacker
   │    ├─ IosEngineCache        download engine artifacts pinned to the SDK's engine hash
   │    ├─ FlutterDebugBundler   frontend_server → app.dill → App.framework (JIT, debug)
   │    ├─ FlutterAotSnapshotter AOT app.dill → gen_snapshot → App.framework/App + dSYM (profile/release)
   │    │    └─ IosGenSnapshotResolver  Flutter's gen_snapshot on macOS, xcross_gen_snapshot releases elsewhere
   │    ├─ Native assets         Dart build hooks → arm64 frameworks + manifest
   │    ├─ SwiftPM plugins       swift build (Darwin SDK) → libFlutterPluginsGenerated.dylib
   │    ├─ RunnerShim            clang / ld64.lld → Runner Mach-O
   │    └─ assemble              Flutter.framework + Info.plist + flutter_assets → .app
   ├─ in-process codesign → install
   └─ CoreDeviceLauncher    RSD tunnel → launch suspended → gdb-remote attach
        └─ HotReloadController   DevFS + VM Service ⇄ frontend_server
```

### 1. Engine artifacts, straight from Flutter's CDN

`IosEngineCache` reads the engine revision from your Flutter SDK (the same hash `flutter` itself pins) and downloads exactly what Flutter's tool would cache: the prebuilt **`Flutter.xcframework`**, the debug **`vm_snapshot_data`** / **`isolate_snapshot_data`** JIT snapshots, the host **`frontend_server`**, and the Flutter **patched Dart SDK**. Your app therefore runs on the *identical* engine binary an Xcode build would embed - xcross never rebuilds or modifies the engine.

### 2. Kernel compilation with `frontend_server`

In debug mode Flutter apps are not compiled to machine code - the Dart VM runs **kernel bytecode** (JIT). `FlutterDebugBundler` drives the same `frontend_server` the Flutter tool uses (against the patched SDK, with your `--dart-define`s and flavor entrypoint) to produce `app.dill`, then lays out `App.framework` exactly like Flutter does:

- `flutter_assets/kernel_blob.bin` - the kernel program
- `flutter_assets/vm_snapshot_data`, `isolate_snapshot_data` - VM heap seeds
- `AssetManifest.bin/json`, `FontManifest.json`, fonts and assets - generated in Dart from your `pubspec.yaml`, replicating Flutter's asset bundling
- The `App.framework` *binary* in a debug build is only a stub - xcross compiles that stub with `clang` targeting `arm64-apple-ios` and writes the framework's `Info.plist` itself.

Because a debug app is pure JIT, no `gen_snapshot` is needed. Profile and release builds instead compile a whole-program AOT kernel and `FlutterAotSnapshotter` lets `gen_snapshot` write `App.framework/App` directly, then extracts its dSYM and strips it, as `flutter build ios` does. `IosGenSnapshotResolver` picks the compiler: the one in your Flutter SDK on macOS, and on Linux and Windows a verified download from the [xcross_gen_snapshot](https://github.com/arxdeus/xcross_gen_snapshot) releases (see the FAQ).

### 3. Native code without Xcode

- **Darwin SDK** - `darwin_sdk_kit` unpacks `Xcode.xip` with pure-Dart **xar**, **pbzx**, and **cpio** readers and assembles a Swift SDK bundle (iOS sysroot + frameworks) usable by upstream Swift/LLVM on Windows and Linux.
- **Runner** - the `Runner` executable (Flutter's `AppDelegate`/`main` shim) is compiled with `clang` and linked with `ld64.lld`, LLVM's Mach-O linker, against `Flutter.xcframework` from the SDK above.
- **Native assets** - Dart package build hooks run through Flutter's native-assets target with cross-platform Apple tool shims. Their output is thinned to arm64, embedded as frameworks, and recorded in `NativeAssetsManifest.json`.
- **Plugins** - SwiftPM iOS plugins are built with `swift build` against the same SDK into a single `libFlutterPluginsGenerated.dylib`, with a generated registrant mirroring Flutter's `GeneratedPluginRegistrant`. A Mach-O rewriter fixes install names and rpaths so the dylibs resolve inside the `.app` bundle.

### 4. Signing and device install, natively

`apple_developer_kit` implements Apple's **GrandSlam** login (with anisette machine attestation from a remote Omnisette server), Developer Services provisioning (certificates, device registration, provisioning profiles), and **in-process Mach-O code signing** - no `codesign`, no `ldid`. Installation goes over the standard device protocols via `pymobiledevice3`.

### 5. iOS 17+ CoreDevice launch

iOS 17 replaced the old debug-launch path with **CoreDevice** over an encrypted **RSD tunnel**. `xcross tunnel` mounts the Developer Disk Image and brings the tunnel up; `CoreDeviceLauncher` then launches the app **suspended**, attaches a minimal **gdb-remote** client (the same protocol `debugserver` speaks) to resume and supervise the process, and port-forwards the **Dart VM Service** from the phone to localhost.

### 6. Hot reload: a faithful DevFS reimplementation

Hot reload is pure Flutter-internals territory, reimplemented protocol-for-protocol:

1. A long-lived `frontend_server` session (from `frontend_server_kit`) holds incremental compile state; a file watcher tracks your `lib/`.
2. On `r`, changed files are recompiled to an **incremental dill**, which is gzip-uploaded to the device via the VM Service's HTTP **DevFS** endpoint (`_createDevFS` + `PUT` - the same `org-dartlang-devfs://` filesystem Flutter's tool uses).
3. xcross calls `reloadSources` on the root isolate, then triggers `ext.flutter.reassemble` so the widget tree rebuilds.
4. `R` (hot restart) resets the compiler, uploads a full dill, and re-runs the app in each `FlutterView` via `_flutter.listViews` / run-in-view - matching Flutter's hot restart semantics.
5. The `frontend_server` is also registered as the VM Service's **expression compiler**, so debugger watch/evaluate works on-device.

### 7. IDE debugging via DAP

`xcross_dap` implements a **Debug Adapter Protocol** server that routes launch/attach, breakpoints, stepping, and hot-reload requests to the same VM Service connection. VS Code reaches it through a shim that intercepts launch configs marked with `"env": { "XCROSS": "true" }` (everything else falls through to Flutter's own adapter); JetBrains IDEs reach it through an LSP4IJ DAP run configuration.

## Credits

Thanks for maintainers for these repositories for their work, i took and adapt a lot from them:

- [xtool](https://github.com/xtool-org/xtool) - cross-platform Xcode replacement that pioneered building and deploying iOS apps with SwiftPM from Linux and Windows.
- [Provision](https://github.com/Dadoum/Provision) - reverse-engineered Apple ADI machine attestation and anisette provisioning; the foundation of xcross's Apple ID authentication approach.
- [anisette-v3-server](https://github.com/Dadoum/anisette-v3-server) - anisette data server powering Apple ID logins without Apple hardware.

## Support

xcross is free and open source. If it saves you a Mac, consider giving back:

- **Contribute** - pull requests are welcome, from typo fixes to new features.
- **Report** - found a bug or missing a feature? [Open an issue](https://github.com/arxdeus/xcross/issues).
- **Donate** - support ongoing development:

  [![ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/E1E0I3G2D)

## License

[AGPL-3.0](LICENSE)

Copyright (C) 2026 Artemis Kushner
