---
title: Setup
description: Install Swift, LLVM and the device tools on Windows, Linux or macOS with one reviewed, confirmed script.
---

`xcross setup` installs the host requirements with your own package manager. It picks a script from a small manifest, shows you exactly what it is about to run, and only runs it after you say yes.

> [!NOTE]
> The manifest-driven `setup` described here (`setup/managers.yaml`, `--manager`) ships in the next release (after 2.1.3). 2.1.3 and earlier install requirements with package managers built into xcross.

```flow
download | managers.yaml | from the release tag
eye | Pick a manager | winget, apt, brew, ...
shield | Show SHA-256 | name, source, command
check | You confirm | `y` or `--yes`
wrench | Script runs | per-package prompts
settings | Toolchains saved | under `toolchains:`
```

## Usage

```sh tab="Linux"
xcross setup                    # apt, dnf or pacman; offers swiftly for Swift
```

```powershell tab="Windows"
xcross setup                    # asks which manager when several are installed
xcross setup --manager winget   # or scoop, choco, direct
```

```sh tab="macOS"
xcross setup                    # Homebrew
```

| Flag               |                                                                                                     |
| ------------------ | --------------------------------------------------------------------------------------------------- |
| `--manager <name>` | Run that manifest entry. Defaults to the one available on this host, asking when there are several. |
| `-y`, `--yes`      | Run the setup script, and every installer it asks about, without confirmation.                      |
| `--refresh-script` | Refresh the cached remote setup scripts without executing anything.                                 |

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross setup</div>

```text
Setup script   apt.sh
Source         https://raw.githubusercontent.com/arxdeus/xcross/v…/setup/apt.sh
Cached at      ~/.cache/setup-scripts/<sha256>.sh
SHA-256        <sha256>
Command        /bin/sh ~/.cache/setup-scripts/<sha256>.sh
Run apt.sh from https://raw.githubusercontent.com/…/setup/apt.sh? [y/N] y
==> Refreshing the apt package index
==> Installing apt packages
==> Installing pymobiledevice3 with pipx
==> xcross requirements installed. Open a new shell so PATH changes from swiftly and pipx take effect.
Setup script completed
Saved toolchains to ~/.config/xcross/config.yaml
```

</div>

## Managers per host

```matrix
Host | Manager | Script | Detected by
macOS | `brew` | `brew.sh` | `brew`
Linux | `apt` | `apt.sh` | `apt-get`
Linux | `dnf` | `dnf.sh` | `dnf`
Linux | `pacman` | `pacman.sh` | `pacman`
Windows | `winget` | `winget.ps1` | `winget`
Windows | `scoop` | `scoop.ps1` | `scoop`
Windows | `choco` | `choco.ps1` | `choco`
Windows | `direct` | `direct.ps1` | fallback, offered only when none of the above is installed
```

Without `--manager`, xcross keeps the entries whose `detect` executables are all on `PATH`. One match runs directly. Several matches prompt `Which one should xcross use?` in a terminal. Without a terminal the first one wins and the log names the others.

### What the scripts install

```cards
code | apt, dnf, pacman | clang, lld, usbmuxd, pipx, Swift build dependencies, then pymobiledevice3 with pipx. Swift via swiftly after confirmation.
package | brew | `llvm` and `lld` (keg-only, so their paths are reported back), checks for a Swift toolchain, pymobiledevice3 with pipx.
download | winget, scoop, choco | VS 2022 Build Tools (MSVC + Windows SDK), Swift 6.4+, LLVM 20+, Python 3.13, then pymobiledevice3.
shield | direct | Same set from vendor installers, each checked against a signature or SHA-256.
```

The Linux scripts enforce the versions the toolchain needs: clang **20+** (Xcode 26 libc++ headers use Clang 20 builtins such as `__builtin_clzg`) and `ld64.lld` **19+** (LLVM 18 and older miswire `_objc_msgSend$<selector>` stubs). When the distro archive is too old, `apt.sh` offers `apt.llvm.org/llvm.sh`, after confirmation. A `ld64.lld` that cannot link for iOS (such as the Swift toolchain's own) is not accepted. See [Native toolchain](native-toolchain.md).

Flutter, JDK and Kotlin/Native stay manual (Kotlin/Native comes from `xcross compose setup`).

## Safety model

```steps
The script is named | | `Setup script`, `Source`, `Cached at`, `SHA-256` and `Command` are logged before anything runs.
You confirm it | | `Run <script> from <source>? [y/N]`. Without a terminal xcross refuses and asks for `--yes`.
Each third-party installer is confirmed again | | `xcross setup wants to download and run <name> from: <url> what: …`
Downloads are bounded | | 30 s timeout, 4 MB size cap, at most 5 redirects, and only to other http(s) URLs.
```

`--yes` sets `XCROSS_SETUP_ASSUME_YES=1` for the script, which skips its per-installer prompts too. Scripts that need root use `sudo` (Linux) or raise their own UAC prompt (Windows). Run `xcross setup` as your normal user: Homebrew refuses root, and swiftly and pipx install into your home directory.

> [!IMPORTANT]
> The default manifest is fetched from the release tag your binary was built from (`main` for development builds), so the **first run needs network**. After that, a failed refresh falls back to the last cached copy.

## Caching and refresh

Remote scripts and the manifest are cached by content hash in a `setup-scripts` directory under the cache root (`${XDG_CACHE_HOME:-~/.cache}/setup-scripts` on Linux and macOS, `%LOCALAPPDATA%\setup-scripts` on Windows). A `<sha256-of-url>.current` pointer names the cached copy, and a copy whose hash no longer matches is ignored.

```sh
xcross setup --refresh-script   # re-download the manifest and every script for this host
```

Refresh downloads the scripts of every manager the manifest lists for your host, installed or not, so you can review them offline. A failing script is logged and skipped.

## Results saved to the config

Scripts can report tool directories that are not on `PATH`. xcross passes a file path in `XCROSS_SETUP_RESULT`, and the script writes one `key=value` per line:

```text
llvm=/opt/homebrew/opt/llvm/bin
llvm=/opt/homebrew/opt/lld/bin
swift=/home/me/.local/share/swiftly/bin
```

Only absolute paths are accepted. `llvm` entries are appended to `toolchains.llvm`, `swift` replaces `toolchains.swift`, and the rest of your YAML is kept as written. The log shows each change (`Config  toolchains.llvm += …`).

> [!NOTE]
> When no config file exists, the directories are only printed. Put them on `PATH`, or create a config with `xcross config` and add them under `toolchains:`.

## Version pins (Windows direct)

`direct.ps1` downloads vendor installers. Pin them with environment variables:

| Variable                | Effect                                                                                                   |
| ----------------------- | -------------------------------------------------------------------------------------------------------- |
| `XCROSS_SWIFT_VERSION`  | Swift release, e.g. `6.4.0`. Default: latest.                                                            |
| `XCROSS_SWIFT_SHA256`   | Also require this SHA-256 (the Apple signature is always checked).                                       |
| `XCROSS_LLVM_VERSION`   | LLVM release, e.g. `22.1.8`. Default: latest from llvm/llvm-project.                                     |
| `XCROSS_LLVM_SHA256`    | Require this digest instead of GitHub's recorded one.                                                    |
| `XCROSS_LLVM_DIR`       | Install root. Default `Program Files\LLVM`. Used when another LLVM is already on `PATH`.                 |
| `XCROSS_PYTHON_VERSION` | Python 3.13.x release, e.g. `3.13.16`.                                                                   |
| `XCROSS_SETUP_ONLY`     | Comma list of `vs,swift,llvm,python`. Installs just those and skips pymobiledevice3 and the final check. |

```powershell
$env:XCROSS_SETUP_ONLY = 'llvm'; $env:XCROSS_LLVM_VERSION = '22.1.8'
xcross setup --manager direct --yes
```

## Your own scripts

Two config keys replace the built-in choice. See [configuration](configuration.md).

```yaml
# Run exactly this script (local path or https URL). --manager is then an error.
setup: https://example.com/team/xcross-setup.sh

# Or: your own manifest, same format as setup/managers.yaml
setup_managers: ./tools/managers.yaml
```

A manifest entry has `name`, `hosts` (`macos`, `linux`, `windows`), optional `detect`, optional `fallback: true`, `script` (path or URL relative to the manifest) and optional `interpreter`. The default interpreter is `/bin/sh` for `.sh` and `powershell -NoProfile -ExecutionPolicy Bypass -File` for `.ps1`. Set `interpreter` (for example `[bash]` or `[pwsh, -NoProfile, -File]`) for any other language.

```yaml
managers:
  - name: nix-profile
    hosts: [linux]
    detect: [nix]
    script: nix-profile.sh
    interpreter: [bash]
```

> [!TIP]
> On NixOS, `setup` is excluded from the CLI: the flake already provides everything. See [NixOS](nixos.md).

## Troubleshooting

<details>
<summary>"No setup manager is available on this … host"</summary>

None of the manifest's `detect` executables is on `PATH`. Install one of the listed managers, or point `setup:` or `setup_managers:` at your own script or manifest.

</details>

<details>
<summary>"xcross setup will not run … without confirmation, and there is no terminal to ask"</summary>

You ran it from CI or a pipe. Review the logged script and SHA-256, then re-run with `xcross setup --yes`.

</details>

<details>
<summary>"&lt;manager&gt; needs &lt;executable&gt;, which is not on PATH"</summary>

You asked for a manager with `--manager` that is not installed. Install it, or pick another one from the list in the message.

</details>

<details>
<summary>"Setup script not run; nothing was changed."</summary>

You answered anything but `y` at the confirmation prompt. Nothing was executed.

</details>

<details>
<summary>Tools still not found after setup</summary>

Open a new shell so `PATH` changes from swiftly, pipx or the Windows installers apply. Then run `xcross flutter doctor` or `xcross compose doctor`.

</details>

## Related

```cards
check | Requirements | What each host needs. | requirements.md
cpu | Native toolchain | How clang, `ld64.lld` and Swift are selected. | native-toolchain.md
settings | Configuration | `toolchains`, `setup`, `setup_managers`. | configuration.md
layers | NixOS | Everything from the flake instead. | nixos.md
```
