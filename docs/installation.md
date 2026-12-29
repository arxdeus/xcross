---
title: Installation
description: Install xcross on Windows or Linux with a one-line installer.
---

The installer downloads the latest release, adds `xcross` to `PATH`, and lists anything missing. Builds ship for Windows x64 / ARM64 and Linux x64 / arm64. On Windows on ARM it picks the native ARM64 build, even from an emulated x64 PowerShell.

```powershell tab="Windows"
irm https://raw.githubusercontent.com/arxdeus/xcross/main/install.ps1 | iex
```

```sh tab="Linux"
curl -fsSL https://raw.githubusercontent.com/arxdeus/xcross/main/install.sh | sh
```

## Then

Open a new terminal first so the new `PATH` applies.

```steps
Install prerequisites | xcross setup | On Linux, Swift 6.4+ first. On Windows it can install Swift for you. See [Requirements](requirements.md).
Extract the iOS SDK once per Xcode archive | xcross sdk install ~/Downloads/Xcode.xip | You are solely responsible for complying with [Apple’s SDK license](darwin-sdk.md#install), which prohibits SDK use on non-Apple-branded hardware.
Verify | xcross flutter doctor | Or `xcross compose doctor` in a Gradle project.
```

## Watch it

<div class="video-embed">
  <iframe
    src="https://www.youtube-nocookie.com/embed/zYlMIdZxUYA"
    title="Build &amp; Run iOS Apps from Windows or Linux (No Mac) | xcross Demo"
    loading="lazy"
    referrerpolicy="strict-origin-when-cross-origin"
    allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share"
    allowfullscreen
  ></iframe>
</div>

## Where it goes

| Host    | Location                    | Override                  |
| ------- | --------------------------- | ------------------------- |
| Windows | `%LOCALAPPDATA%\xcross\bin` | `$env:XCROSS_INSTALL_DIR` |
| Linux   | `/usr/local/bin/xcross`     | `INSTALL_DIR`             |

Pin a version with `XCROSS_VERSION=v2.1.3` on either host. Profile and release (AOT) Flutter builds need 2.0.3 or later, so don't pin anything older.

The release is an ahead-of-time compiled binary plus the native libraries it loads at runtime, so no Dart toolchain is needed. Keep the layout intact:

```text tab="Linux"
$INSTALL_DIR/xcross             # default /usr/local/bin
$INSTALL_DIR/xcrun              # the xcrun shim native-asset hooks call
<prefix>/lib/                   # libdartaot*, OpenAppleMacrosServer, ...
<prefix>/share/licenses/xcross  # XCROSS_LICENSE_DIR
```

```text tab="Windows"
%LOCALAPPDATA%\xcross\
  bin\xcross.exe                # AOT executable, finds ..\lib at runtime
  bin\xcrun.exe                 # the xcrun shim native-asset hooks call
  lib\OpenAppleMacrosServer.exe # Swift macro server + Swift runtime DLLs
  THIRD_PARTY_LICENSES\
```

`<prefix>` is the parent of `INSTALL_DIR`, so the default libraries land in `/usr/local/lib`. The Linux installer uses `sudo` only when those directories need it. On Windows, `bin`, `lib` and `THIRD_PARTY_LICENSES` are wiped before extraction so an upgrade never mixes releases, and no Administrator rights are needed.

```sh
# Into your home directory, no sudo:
XCROSS_VERSION=v2.1.3 INSTALL_DIR="$HOME/.local/bin" sh install.sh
```

```powershell
$env:XCROSS_INSTALL_DIR = 'D:\tools\xcross'
irm https://raw.githubusercontent.com/arxdeus/xcross/main/install.ps1 | iex
```

## What the installer does

```steps
Pick the asset | | Matches OS and CPU. Windows on ARM gets the ARM64 build even from emulated x64 PowerShell.
Download | | The release archive from GitHub Releases. On Linux, also the ADI license notice.
Check the archive | | It must contain `bin/xcross` and `bin/xcrun` (`.exe` on Windows). Linux also requires `lib/`.
Install and verify | | Runs `xcross --help` to prove the install works.
PATH | | Adds the install directory to your shell profile (or user `PATH` on Windows).
Report | | Lists missing prerequisites: Swift, LLVM (Clang 20+, plus `ld64.lld` on Linux), Flutter, Python 3. Hints only, never a failure.
```

The installer never runs `xcross setup` itself.

<details>
<summary>Build from a checkout</summary>

`./install.sh --local` builds xcross and its native libraries from the current checkout instead of downloading a release. This is also how you install on macOS, which has no prebuilt release asset.

</details>

## Verify a release

For Windows executable signatures, see the [Code signing policy](code-signing-policy.md).

Every archive carries a SLSA build provenance attestation tying it to the commit it was built from. `SHA256SUMS.txt` sits next to the archives for plain integrity checks.

```sh
gh attestation verify xcross-linux-x64.tar.gz \
  --repo arxdeus/xcross \
  --signer-workflow arxdeus/xcross/.github/workflows/release.yml
```

## Update, completion

```sh
xcross update                      # verified self-update
xcross completion >> ~/.bashrc     # or ~/.zshrc
```

> [!TIP]
> On NixOS, skip the installer and use the flake. See [NixOS](nixos.md).

## Uninstall

`xcross auth clean` deletes your Apple sessions, certificates and private keys. Run it before you remove the binary.

```powershell tab="Windows"
xcross auth clean
Remove-Item -Recurse "$env:LOCALAPPDATA\xcross"   # xcross and its caches
Remove-Item -Recurse "$env:APPDATA\xcross"        # config and Darwin SDK
$path = [Environment]::GetEnvironmentVariable('Path', 'User') -split ';'
$path = $path | Where-Object { $_ -ne "$env:LOCALAPPDATA\xcross\bin" }
[Environment]::SetEnvironmentVariable('Path', ($path -join ';'), 'User')
```

```sh tab="Linux"
xcross auth clean
sudo rm /usr/local/bin/xcross /usr/local/bin/xcrun
sudo rm /usr/local/lib/libdartaotxcross.so /usr/local/lib/libdartaotxcrun.so /usr/local/lib/OpenAppleMacrosServer
sudo rm -r /usr/local/share/licenses/xcross
rm -r ~/.cache/xcross ~/.config/xcross       # caches, config and Darwin SDK
```

Adjust the paths if you installed elsewhere. On Linux, also remove the `PATH` line the installer added to your shell profile if you chose a directory that was not on `PATH`. Toolchains installed by `xcross setup` stay. Remove them with the package manager that installed them.

## Related

```cards
check | Requirements | What your host needs. | requirements.md
wrench | Setup | Install Swift, LLVM and device tools. | setup.md
archive | Darwin SDK | Extract the iOS SDK from `Xcode.xip`. | darwin-sdk.md
play | Quick start | Run your first app. | quick-start.md
```
