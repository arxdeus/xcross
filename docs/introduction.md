---
title: Introduction
description: xcross runs and debugs cross-platform (Flutter / CMP) iOS apps on a real iPhone, natively from Windows or Linux. No Mac required.
---

xcross builds, signs, installs, launches and debugs **Flutter** and **Compose Multiplatform** iOS apps on a real iPhone, straight from Windows or Linux. No Mac, no Xcode.

```flow
monitor | Windows / Linux | your machine
code | Flutter or CMP | your project
cpu | xcross | build · sign · launch
smartphone | iPhone | iOS 17+
```

## What you get

```matrix
Feature | Flutter | Compose
Build `.app` / `.ipa` | yes | yes
Install + launch on device | yes | yes
Reload loop | yes: hot reload `r` / `R` | partial: fast restart `--watch`
Breakpoints + DevTools | yes: VS Code, JetBrains | partial: native attach, no Kotlin DAP yet
USB and Wi-Fi | yes | yes
Free Apple ID signing | yes | yes
Offline runs after the first | yes | yes
Windows / Linux ARM64 hosts | yes | no
```

## Pick your path

```cards
flutter | Flutter | Hot reload, breakpoints and DevTools. | quick-start.md
kotlin | Compose Multiplatform | Kotlin/Native builds with a fast restart loop. | compose.md
download | Install | One-line installer for Windows or Linux. | installation.md
help | FAQ | Limits, CI, accounts, plugins. | faq.md
```

## Limits

> [!IMPORTANT]
> Devices need **iOS 17+**. Flutter runs are **debug (JIT)** only, since release/AOT needs `gen_snapshot` on macOS. There is no Simulator run mode.

xcross is AGPL-3.0 licensed (since 2.0) and lives at [github.com/arxdeus/xcross](https://github.com/arxdeus/xcross). It builds on ideas from [xtool](https://github.com/xtool-org/xtool) and [Provision](https://github.com/Dadoum/Provision).
