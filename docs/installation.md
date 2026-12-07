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

```steps
Install prerequisites | xcross setup | On Linux, Swift 6.4+ first. On Windows it can install Swift for you. See [Requirements](requirements.md).
Extract the iOS SDK | xcross sdk install ~/Downloads/Xcode.xip | Once per Xcode archive. Open a new terminal first so the new `PATH` applies.
Verify | xcross flutter doctor | Or `xcross compose doctor` in a Gradle project.
```

## Watch it

<div class="video-embed">
  <iframe
    src="https://www.youtube-nocookie.com/embed/L8xhsSMJ8fU"
    title="Run and Debug Flutter iOS on Linux using xcross.sh | From Install to Run"
    loading="lazy"
    referrerpolicy="strict-origin-when-cross-origin"
    allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share"
    allowfullscreen
  ></iframe>
</div>

## Where it goes

| Host | Location | Override |
|---|---|---|
| Windows | `%LOCALAPPDATA%\xcross\bin` | `$env:XCROSS_INSTALL_DIR` |
| Linux | `/usr/local/bin/xcross` | `INSTALL_DIR` |

Pin a version with `XCROSS_VERSION=v2.0.2` on either host.

## Verify a release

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
