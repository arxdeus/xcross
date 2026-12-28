<div align="center">

<a href="https://xcross.sh">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="https://xcross.sh/readme-hero-light.png">
    <img alt="xcross: Ship iOS apps without a Mac. Flutter, Compose Multiplatform, and Swift / Xcode on a real iPhone, from Windows or Linux." src="https://xcross.sh/readme-hero-dark.png" width="100%">
  </picture>
</a>

[![Latest release](https://img.shields.io/github/v/release/arxdeus/xcross?style=flat-square&label=release&color=9dc3f6&labelColor=1b2330)](https://github.com/arxdeus/xcross/releases)
[![Integration Tests](https://img.shields.io/github/actions/workflow/status/arxdeus/xcross/integration.yml?branch=main&style=flat-square&label=tests&labelColor=1b2330)](https://github.com/arxdeus/xcross/actions/workflows/integration.yml)
[![GitHub stars](https://img.shields.io/github/stars/arxdeus/xcross?style=flat-square&label=stars&color=9dc3f6&labelColor=1b2330)](https://github.com/arxdeus/xcross/stargazers)
[![License: AGPL v3](https://img.shields.io/badge/license-AGPL--3.0-9dc3f6?style=flat-square&labelColor=1b2330)](LICENSE)

[Website](https://xcross.sh) • [Demo video](https://youtu.be/L8xhsSMJ8fU) • [Install](#installation) • [Quick start](#quick-start) • [CI/CD](#cicd) • [Docs](#documentation) • [FAQ](#faq)

</div>

xcross builds your iOS app with the official Swift and LLVM toolchains, signs it with your Apple ID or an App Store Connect API key, installs it on a real iPhone, launches it, and gives you hot reload, all from a Windows or Linux machine (macOS works too). It supports **Flutter**, **[DartNative](docs/dartnative.md)**, **Compose Multiplatform**, and **Swift / Xcode** projects (`.xcodeproj`, `.xcworkspace`, and `Package.swift`), and is not a wrapper around `flutter build ios` or `xcodebuild`. See [How it works](docs/how-it-works.md).

| Feature | Details |
|---|---|
| **Native Windows & Linux** | Runs on the host with official Swift and LLVM toolchains. No VM, no WSL, no macOS |
| **Hot reload & restart** | Full `r` / `R` workflow on a real iPhone (iOS 17+) |
| **All build modes** | Debug (JIT) with hot reload, profile and release (AOT) `.app` / `.ipa` |
| **Signing & install** | Apple ID (a free account works) or App Store Connect API key |
| **TestFlight & App Store** | Distribution signing and `xcross upload` to App Store Connect |
| **USB and Wi-Fi** | Run over a cable or wirelessly after a one-time pairing |
| **Flutter, Compose & Swift** | Flutter apps with native plugins, Kotlin Multiplatform apps with Compose or SwiftUI hosts, and native Xcode (`.xcodeproj`/`.xcworkspace`) or SwiftPM (`Package.swift`) apps |
| **IDE debugging** | VS Code (F5, breakpoints, DevTools) and JetBrains IDEs via DAP |
| **CI/CD** | GitHub Action, GitLab component, and fastlane plugin for Linux and Windows runners |

## Requirements

| What | Notes |
|---|---|
| [Swift](https://www.swift.org/install/) **6.4+** | Install it yourself first (on macOS, the Swift paired with your Xcode) |
| LLVM (clang 20+, `ld64.lld` 19+), Python 3 + `pymobiledevice3` | Installed by `xcross setup` |
| A complete `Xcode.xip` | From [xcodereleases.com](https://xcodereleases.com/). Used once as SDK input, never installed or run |
| [Flutter](https://flutter.dev) or JDK 21+ | Flutter apps, or Compose Multiplatform apps (not needed for Swift / Xcode projects) |
| A physical iPhone on **iOS 17+** | Simulator builds are build-only |

> [!IMPORTANT]
> `xcross sdk install` builds the Darwin SDK for the Swift toolchain that is active at the time. If you switch Swift later (`swiftly use`, a distro upgrade), run `xcross sdk install` again. Pick your Swift version first.

Full matrix, host architectures and Windows USB drivers: [Requirements](docs/requirements.md).

## Installation

The installers download the latest release, add xcross to your `PATH`, and print any missing prerequisites.

**Windows** (PowerShell):

```powershell
irm https://raw.githubusercontent.com/arxdeus/xcross/main/install.ps1 | iex
```

**Linux:**

```sh
curl -fsSL https://raw.githubusercontent.com/arxdeus/xcross/main/install.sh | sh
```

**macOS** has no prebuilt release. Build from a checkout (needs Dart):

```sh
git clone https://github.com/arxdeus/xcross && cd xcross && ./install.sh --local
```

**NixOS / Nix:** the repository is a flake with xcross and its toolchain. See [NixOS](docs/nixos.md).

Open a new terminal afterwards so the updated `PATH` applies. Install locations and options: [Installation](docs/installation.md).

### Verifying a release

Every release archive carries a [SLSA build provenance attestation](https://docs.github.com/actions/security-for-github-actions/using-artifact-attestations) tied to the commit it was built from, plus a `.sha256` sidecar and `SHA256SUMS.txt`:

```sh
gh attestation verify xcross-linux-x64.tar.gz \
  --repo arxdeus/xcross \
  --signer-workflow arxdeus/xcross/.github/workflows/release.yml \
  --source-digest <commit-sha-from-the-release-notes>
```

### Code signing policy

Free code signing provided by [SignPath.io](https://about.signpath.io), certificate by [SignPath Foundation](https://signpath.org). The application is in progress, and releases up to 2.4.2 are not signed. Team roles, signed files and the privacy policy: [Code signing policy](docs/code-signing-policy.md).

To remove xcross, see [Uninstall](docs/installation.md#uninstall).

### Updating

```sh
xcross update --check   # is there a newer release?
xcross update           # download, verify, and swap it in
```

Pinning a tag, branch, or commit: [Updates](docs/updates.md).

## Quick start

### 1. Set up the machine (once)

Install Swift 6.4+ first. On Linux, [swiftly](https://www.swift.org/install/linux/) is the easiest route:

```sh
curl -O "https://download.swift.org/swiftly/linux/swiftly-$(uname -m).tar.gz"
tar zxf "swiftly-$(uname -m).tar.gz" && ./swiftly init --quiet-shell-followup
. "${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}/env.sh"
swift --version
```

On Windows, `xcross setup` can install Swift for you, after asking. On macOS, use the Swift from Xcode or the Command Line Tools.

Then install the remaining tools:

```sh
xcross setup                                 # LLVM, Python, pymobiledevice3 (asks before each step)
```

`xcross setup` picks the script for your package manager (winget, Scoop, Chocolatey, apt, dnf, pacman, Homebrew), shows its source and SHA-256, and asks before running it. Use `--manager <name>` to choose one and `--yes` to skip prompts. See [Host setup](docs/setup.md).

Next, extract the iOS SDK from `Xcode.xip`. See [Darwin SDK](docs/darwin-sdk.md).

> [!WARNING]
> **You are solely responsible for complying with Apple’s SDK license.** Sections 2.5 and 2.7 of the [Xcode and Apple SDKs Agreement](https://www.apple.com/legal/sla/docs/xcode.pdf) prohibit installing or using the iOS SDK on non-Apple-branded hardware.

```sh
xcross sdk install ~/Downloads/Xcode.xip     # once, takes a while
```

For Compose Multiplatform, also run `xcross compose setup` (needs JDK 21+).

### 2. Sign in to Apple (once)

```sh
xcross auth --apple-id you@example.com      # password + 2FA once, free account works
# or, for paid teams and CI:
xcross auth --issuer-id <uuid> --key-id <id> --private-key AuthKey.p8
```

> [!WARNING]
> Use a secondary Apple ID, not your primary one. Apple may treat sign-ins from non-Mac hosts as unusual activity and lock the account.

Which credential to pick, remote anisette servers, and offline signing: [Authentication](docs/authentication.md).

### 3. Check your project

```sh
cd my_flutter_app
xcross flutter doctor      # or: xcross compose doctor, xcross swift doctor
```

Read-only. It checks the project, toolchain, SDK, sign-in, and connected devices. Fix anything red, then re-run. See [flutter doctor](docs/flutter-doctor.md).

For a new SwiftPM iOS app, scaffold one first with `xcross swift new MyApp`. Existing `.xcodeproj` and `.xcworkspace` projects build directly with zero configuration. See [Swift and Xcode apps](docs/swift.md).

### 4. Connect the iPhone

Enable Developer Mode on the iPhone, plug it in, tap **Trust This Computer**, then start the tunnel once per reconnect:

```sh
xcross tunnel            # Administrator PowerShell on Windows, sudo on Linux
```

See [Devices](docs/devices.md) and [Tunnel](docs/tunnel.md).

### 5. Run

```sh
xcross flutter run                # build, sign, install, launch, hot reload
xcross compose run --watch        # Compose: press r to rebuild and relaunch
xcross swift run --watch          # Swift / Xcode: press r to rebuild and relaunch
```

| Key | Flutter | Compose / Swift (`--watch`) |
|---|---|---|
| `r` | Hot reload | Rebuild, reinstall, relaunch |
| `R` | Hot restart | |
| `q` / `Ctrl-C` | Quit | Quit |

The first build downloads engine artifacts and compiles native plugins, so it is slower than the ones after it. With several iPhones attached you get a picker, or pass `-u <UDID>`.

On the first device run, xcross asks whether to register the original bundle id or an `XCR-` prefixed one and saves the answer as `bundle_id` in your project. Commit it so CI and IDE runs agree. See [Bundle identity](docs/bundle-identity.md).

### 6. Optional next steps

```sh
xcross tunnel --wifi && xcross flutter run --wifi   # go wireless, see docs/wireless.md
xcross ide vscode                                   # or: xcross ide idea
xcross flutter install                              # release build that stays on the phone
xcross flutter build --release --ipa                # unsigned .ipa in build/xcross-ios/
xcross swift build --target-platform simulator      # Swift / Xcode Simulator .app (any host)
```

## Release builds and TestFlight

```sh
xcross flutter build --release --ipa --export-method app-store --build-number 42
xcross upload build/xcross-ios/Runner.ipa
```

Sign in with the App Store Connect API key of the team that owns the app, and create the app record in App Store Connect first. xcross issues a separate Apple Distribution identity (or imports yours with `xcross auth --import-distribution identity.pem`) and never revokes it. See [Distribution](docs/distribution.md) and [flutter build](docs/flutter-build.md).

## Configuration

Out of the box xcross uses whatever is on `PATH`. An optional YAML config pins where Swift, LLVM, Flutter, and the SDK live:

```yaml
toolchains:
  swift: /opt/swift/usr/bin
  llvm: [/opt/llvm/bin]
roots:
  flutterSdk: /opt/flutter
```

Edit it with `xcross config`, check it with `xcross config validate`. A per-project Flutter SDK (FVM, puro) goes into `xcross_project.yaml` or under `xcross:` in `pubspec.yaml`:

```yaml
roots:
  flutterSdk: .fvm/flutter_sdk
```

See [Configuration](docs/configuration.md) and [Environment variables](docs/environment-variables.md).

## CI/CD

A [GitHub Action](action.yml), a [GitLab CI/CD component](ci/gitlab/README.md) and a [fastlane plugin](ci/fastlane/README.md) build and sign on Linux and Windows runners. They install a verified xcross release and the toolchain, cache the Darwin SDK, and sign in with an App Store Connect API key.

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

Save your signing identity once so CI never issues a new certificate per run. TestFlight uploads, GitLab, and fastlane: [CI/CD](docs/ci.md).

## Command reference

| Command | Description |
|---|---|
| `xcross setup` | Install host dependencies through your package manager, after asking |
| `xcross sdk install <Xcode.xip>` / `sdk clean` | Extract or remove the private Darwin SDK |
| `xcross auth` / `auth clean` | Save Apple ID or App Store Connect credentials / delete them and all signing material |
| `xcross tunnel [--wifi]` | Mount the Developer Disk Image and start the iOS 17+ tunnel over USB or Wi-Fi |
| `xcross flutter doctor` | Read-only check of project, toolchain, SDK, sign-in, and devices |
| `xcross inspect <ipa\|app>` | Inspect an `.ipa` or `.app` bundle (signing, entitlements, Info.plist, binaries) |
| `xcross inspect project` | Check iOS project settings, push, Firebase, and app version (Flutter, SwiftPM, Xcode) |
| `xcross inspect devices [--json] [--watch]` | List connected iPhones or watch for connection changes |
| `xcross inspect logs [--app <bundle-id>]` | Stream and filter live iPhone logs over USB |
| `xcross inspect crash list` / `pull` | List or save iPhone crash reports |
| `xcross dn doctor` | [Check the DartNative SDK and iOS setup](docs/dartnative-doctor.md) with or without a project |
| `xcross dn install` | Build (release by default), sign, and install a DartNative app without launching it |
| `xcross dn build` / `run` | Build a DartNative `.app` or `.ipa` / run on an iPhone (iOS 17+) with debug hot reload |
| `xcross flutter run` | Build, sign, install, launch, hot reload |
| `xcross flutter build` | Build a debug, profile, or release `.app` / `.ipa`, unsigned or signed |
| `xcross flutter install` | Build (release by default), sign, and install without a debugger |
| `xcross flutter precache` / `clean` | Prefetch engine artifacts / clear this project's xcross caches |
| `xcross compose setup` / `doctor` | Install Kotlin/Native helpers / check a Compose project |
| `xcross compose build` / `run [--watch]` | Build a KMP framework, `.app` or `.ipa` / run it on a device |
| `xcross compose install` | Build (release by default), sign, and install a Compose app without a debugger |
| `xcross swift new <name>` / `doctor` | Create a SwiftUI SwiftPM app / check a SwiftPM or Xcode project |
| `xcross swift build` / `run [--watch]` | Build a native Xcode or SwiftPM `.app` / `.ipa` or run it on a device |
| `xcross swift install` / `clean` | Build (release by default), sign, and install / clear Swift build outputs |
| `xcross upload <ipa>` | Upload an App Store-signed IPA to App Store Connect |
| `xcross ide vscode` / `ide idea` | Set up IDE debugging |
| `xcross config` / `config show` / `config validate` | Edit, print, or validate the config |
| `xcross cache prune` | Remove engine artifacts no Flutter SDK uses anymore |
| `xcross update` | Update to the latest verified release |
| `xcross completion` | Print a shell-completion script |

Every flag of every command: [CLI reference](docs/cli.md), or `xcross <command> --help`.

## Documentation

| Topic | Pages |
|---|---|
| Getting started | [Introduction](docs/introduction.md) • [Requirements](docs/requirements.md) • [Installation](docs/installation.md) • [Host setup](docs/setup.md) • [Darwin SDK](docs/darwin-sdk.md) • [Quick start](docs/quick-start.md) • [NixOS](docs/nixos.md) |
| DartNative | [Get started](docs/dartnative.md) • [Doctor](docs/dartnative-doctor.md) • [Build](docs/dartnative-build.md) • [Run and hot reload](docs/dartnative-run.md) • [Install](docs/dartnative-install.md) |
| Flutter | [flutter run](docs/flutter-run.md) • [Hot reload](docs/hot-reload.md) • [flutter build](docs/flutter-build.md) • [Plugins](docs/flutter-plugins.md) • [flutter doctor](docs/flutter-doctor.md) |
| Compose Multiplatform | [Overview](docs/compose.md) • [Project detection](docs/compose-project.md) • [Build and run](docs/compose-run.md) • [SwiftUI hosts](docs/compose-swiftui.md) • [Kotlin/Native](docs/kotlin-native.md) |
| Swift & Xcode | [Swift and Xcode apps](docs/swift.md) • [Native Xcode projects](docs/swift.md#native-xcode-projects) • [SwiftPM apps](docs/swift.md#swiftpm-apps) • [Simulator builds](docs/swift.md#simulator-builds) |
| Devices | [Devices](docs/devices.md) • [Tunnel](docs/tunnel.md) • [Wi-Fi](docs/wireless.md) • [Debugging](docs/debugging.md) • [IDE integration](docs/ide-integration.md) |
| Signing and bundle | [Authentication](docs/authentication.md) • [Code signing](docs/code-signing.md) • [Distribution](docs/distribution.md) • [Bundle identity](docs/bundle-identity.md) • [Entitlements](docs/entitlements.md) • [App resources](docs/app-resources.md) • [App extensions](docs/app-extensions.md) |
| Toolchain | [Native toolchain](docs/native-toolchain.md) • [SwiftPM](docs/swiftpm.md) • [Swift macros](docs/swift-macros.md) |
| Reference | [CI/CD](docs/ci.md) • [CLI](docs/cli.md) • [Configuration](docs/configuration.md) • [Environment variables](docs/environment-variables.md) • [Caching](docs/caching.md) • [Updates](docs/updates.md) • [Security](docs/security.md) • [Troubleshooting](docs/troubleshooting.md) • [FAQ](docs/faq.md) |
| Project setup | [Hosts and targets](docs/architecture.md) • [Project dependencies](docs/packages.md) |
| Contributors | [Architecture](docs/_contributors/architecture.md) • [Workspace packages](docs/_contributors/packages.md) |

The CLI guides are published at [xcross.sh/docs](https://xcross.sh/docs).

## FAQ

<details>
<summary><b>Do I need a Mac or a paid Apple account?</b></summary>

xcross runs on Windows and Linux. You are solely responsible for complying with [Apple’s SDK license](https://www.apple.com/legal/sla/docs/xcode.pdf), which prohibits using the iOS SDK on non-Apple-branded hardware.

A free Apple ID is enough to build, sign, and run on your own devices. TestFlight, the App Store, and API-key sign-in need the paid Apple Developer Program.
</details>

<details>
<summary><b>Do my Flutter plugins work?</b></summary>

Swift Xcode projects and workspaces, Compose SwiftUI hosts and Flutter iOS apps can use [CocoaPods](docs/requirements.md#cocoapods). A project Podfile triggers `pod install`, which runs Ruby code and hooks. Build only trusted projects. Without `ios/Podfile`, Flutter on Windows and Linux prefers SwiftPM and can translate [supported plugin podspecs](docs/flutter-plugins.md) without Ruby.
</details>

<details>
<summary><b>Why does <code>xcross tunnel</code> need Administrator or root?</b></summary>

iOS 17+ exposes developer services only through an encrypted tunnel, and creating its network interface needs elevation. Run it once per device reconnect. See [Tunnel](docs/tunnel.md).
</details>

<details>
<summary><b>Builds fail with "this SDK is not supported by the compiler"</b></summary>

The Darwin SDK was installed for a different Swift toolchain. Switch back to it, or run `xcross sdk install ~/Downloads/Xcode.xip` again. See [Troubleshooting](docs/troubleshooting.md#toolchain).
</details>

<details>
<summary><b>Is my Apple ID password stored?</b></summary>

No. `xcross auth` stores only the resulting Developer Services session. See [Security](docs/security.md).
</details>

More answers in the [FAQ](docs/faq.md) and [Troubleshooting](docs/troubleshooting.md).

## Credits

Thanks to the maintainers of these projects. xcross took and adapted a lot from them:

- [xtool](https://github.com/xtool-org/xtool) - cross-platform Xcode replacement that pioneered building and deploying iOS apps with SwiftPM from Linux and Windows.
- [Provision](https://github.com/Dadoum/Provision) - reverse-engineered Apple ADI machine attestation and anisette provisioning, the foundation of xcross's Apple ID authentication.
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
