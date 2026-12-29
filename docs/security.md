---
title: Security
description: Know exactly what xcross stores, what it verifies before running anything it downloads, and which servers it talks to.
---

xcross handles Apple credentials, signing keys and downloaded executables. This page lists what it keeps on disk, how it protects it, what it checks before it trusts a download, and every network endpoint it contacts.

> **Build only trusted projects.** A [project Podfile](requirements.md#cocoapods) triggers CocoaPods automatically. Review the Podfile, Ruby dependencies and installation hooks before building, especially on CI runners with access to signing keys. These scripts can access files, environment variables and network endpoints available to the build account.

```cards
lock | Sealed sessions | Apple ID sessions are AES-256-GCM encrypted, keyed to this machine and user.
key | Owner-only files | Credentials and keys are written atomically, mode 600 on POSIX.
shield | Verified downloads | Releases, setup scripts and AOT compilers are checked by SHA-256.
check | Signed releases | Every release archive carries a SLSA build provenance attestation.
archive | Contained SDK extraction | Archive paths and symlinks can't escape the SDK root.
alert | No silent scripts | Setup scripts show source and SHA-256 and wait for `y`.
```

## What is stored where

Everything lives under the config directory: `%APPDATA%\xcross` on Windows, `$XDG_CONFIG_HOME/xcross` or `~/.config/xcross` on Linux and macOS. See [Configuration](configuration.md#where-it-lives).

| File                          | Holds                                                  | Protection                            |
| ----------------------------- | ------------------------------------------------------ | ------------------------------------- |
| `local.key`                   | 32 random bytes, generated on first use                | owner-only (mode 600)                 |
| `grandslam-session.json`      | Apple ID session tokens                                | sealed with `LocalCipher`, owner-only |
| `anisette-state.json`         | anisette identity (`localUserUid`, provisioning state) | owner-only, not sealed                |
| `appstoreconnect.json`        | `issuerId`, `keyId`, `privateKeyPath`                  | owner-only, not sealed                |
| `signing/<account>/identity/` | development certificate and its private key            | owner-only                            |
| `signing/<account>/profiles/` | provisioning profiles, one directory per bundle id     | on disk                               |

Your Apple ID password is never stored. The App Store Connect `.p8` stays where you keep it. xcross only records its path.

> [!NOTE]
> The anisette state is deliberately not sealed. Losing the key file would make it unreadable, and its provisioning data can't be re-obtained. Only re-obtainable material (a session you can get back by signing in again) is sealed.

### How sessions are sealed

```flow
key | `local.key` | 32 random bytes, per user
cpu | Machine id | `/etc/machine-id`, `IOPlatformUUID` or `MachineGuid`
lock | HKDF-SHA256 | info `xcross.local-cipher.v1`
shield | AES-256-GCM | 12-byte nonce, 128-bit tag
```

The sealed file is a JSON envelope (`xcrossSealed: 1`) that records `alg`, `kdf`, `bind`, `nonce` and `data`. Because the envelope names its binding, a machine-id lookup that later fails can't silently derive a different key.

```matrix
Threat | Protected?
Config dir leaks via backup, dotfiles sync, `git add`, stray archive | yes: inert on any other machine
Config dir copied to another machine | yes: the machine id is not in the directory
Upgrading or reinstalling xcross | not affected: no key material comes from the binary
Code already running as your user | no: it can read `local.key`
```

> [!IMPORTANT]
> The key is not a constant baked into the binary. xcross ships public binaries, so such a key would be obfuscation, not encryption. Only an OS keychain with a user-presence prompt defends against code running as you.

<details>
<summary>Containers and ephemeral CI images</summary>

Hosts that regenerate their machine id on every run can't open sessions sealed on a previous run. Set `XCROSS_SESSION_BINDING=key-only` so the key derives from `local.key` alone. The config directory then becomes portable together with its key file, so treat it like a secret.

</details>

<details>
<summary>File writes and permissions</summary>

`SecureFile` writes to a uniquely named temporary file created exclusively, restricts it to its owner, flushes, then renames it into place. A crash never leaves a half-written credential. On load, `appstoreconnect.json` is re-hardened, which repairs files written by older versions or under a permissive umask. On Windows, POSIX modes don't apply and `dart:io` has no ACL API, so hardening is a no-op. Files rely on `%APPDATA%` being per-user.

</details>

### Signing out

```sh
xcross auth clean
```

Deletes `appstoreconnect.json` (the `.p8` itself stays where you keep it), the Apple ID session, its anisette state, the `local.key` sealing key, and the whole `signing/` directory with every certificate, private key and provisioning profile xcross minted. Unrelated state in the config directory, such as the update-check cache, stays. It also removes the `adi/` directory of ADI libraries left over from older versions. See [Authentication](authentication.md).

## Anisette and third parties

Apple ID sign-in always uses a remote Omnisette server for machine attestation: `https://mac-ani.jkcoxson.com` by default, or `--anisette-url` / `XCROSS_ANISETTE_URL`. The URL is stored with the session.

> [!WARNING]
> A public Omnisette server is a third party. The operator sees your IP and login and signing traffic, and holds the device identity your account is attested against. Prefer a [self-hosted server](https://github.com/SideStore/omnisette-server) and a secondary Apple ID. An App Store Connect API key avoids anisette entirely.

## Setup scripts

`xcross setup` never runs a script you haven't seen.

```steps
Fetch the manifest | | `setup/managers.yaml` from the release tag, or your own via `setup_managers:` in the config.
Download the script | | Cached by its SHA-256 content hash. A cached copy is reused only if its digest still matches.
Show and ask | xcross setup | Prints the script name, source URL and SHA-256, then waits for `y`.
Run | | The script asks again before each package. `--yes` sets `XCROSS_SETUP_ASSUME_YES=1` and accepts all.
Record results | | Tool directories come back through `XCROSS_SETUP_RESULT` and land under `toolchains`.
```

### Authenticode and vendor checksums on Windows

When a Windows script downloads a vendor installer itself (`direct.ps1`, and the Build Tools or Swift fallbacks in `scoop.ps1` and `choco.ps1`):

- **Visual Studio Build Tools** and **Swift** installers run only with a `Valid` Authenticode signature whose signer is Microsoft or Apple. Otherwise: `Refusing to run <name>: signature <status>, signer <subject>.`
- **LLVM** and **Python** installers must match the SHA-256 that GitHub or python.org publishes. Python must also carry the Python Software Foundation signature.
- `XCROSS_SWIFT_VERSION`, `XCROSS_LLVM_VERSION` and `XCROSS_PYTHON_VERSION` pin versions. Swift and LLVM also take an optional `XCROSS_SWIFT_SHA256` / `XCROSS_LLVM_SHA256`. Python is always checked against python.org's published SHA-256.

Installers that need elevation raise their own UAC prompt.

## Release verification

```flow
code | Tag | `release.yml`
cpu | Build + test | analyze, test, smoke `xcrun`
shield | Attest | `actions/attest-build-provenance`
archive | Publish | archive + `.sha256` + `SHA256SUMS.txt`
```

Every release archive is signed with a SLSA build provenance attestation binding its digest to the commit it was built from. The release job refuses to publish an artifact whose provenance doesn't match. Check one yourself:

```sh
gh attestation verify xcross-linux-x64.tar.gz \
  --repo arxdeus/xcross \
  --signer-workflow arxdeus/xcross/.github/workflows/release.yml \
  --source-digest <commit-sha-from-the-release-notes>
```

Windows archives are published before signing. After approval, the archives and checksums are replaced with versions containing Authenticode-signed xcross executables. See the [Code signing policy](code-signing-policy.md).

### Self-update

`xcross update` refuses anything it can't verify:

- The tag must parse as a release version. Otherwise `refusing to install from a non-release tag`, because a tag with path segments could fetch both the archive and its checksums from somewhere else.
- The archive must have an entry in the release's `SHA256SUMS.txt` and match it. A missing entry fails with `SHA256SUMS.txt has no entry for <name>; refusing to install`. Malformed or duplicate lines are rejected.
- Extraction happens in a scratch `xcross-update-*` directory. Files are swapped in only after that, and any failure after the first swap rolls the whole set back.
- The new binary is started with `--version` under `XCROSS_SELF_UPDATE_VERIFY` before the update counts. A damaged archive is refused instead of partially extracted.

See [Updates](updates.md).

## Downloaded build artifacts

```matrix
Artifact | Source | Check
Flutter engine artifacts | `storage.googleapis.com/flutter_infra_release` | pinned to your SDK's engine revision
iOS AOT `gen_snapshot` (Linux, Windows) | `github.com/arxdeus/xcross_gen_snapshot` releases | engine revision + SHA-256 of the zip + SHA-256 of the executable
Kotlin/Native prebuilt | `repo.maven.apache.org` | HTTPS from Maven Central, no pinned per-version digest
Setup scripts | `raw.githubusercontent.com/arxdeus/xcross/<tag>` | SHA-256 shown and confirmed
xcross releases | GitHub releases | `SHA256SUMS.txt`, SLSA attestation
```

xcross does not run downloaded tools in an OS sandbox. Checks happen before use, and compilers run as your user, so the sources above are the trust boundary.

> [!TIP]
> Want your own AOT compiler instead of the downloaded one? Set `ios_gen_snapshot` in the config.

SwiftPM dependency resolution runs Git with prompts disabled (`GIT_TERMINAL_PROMPT=0`, empty `GIT_ASKPASS`/`SSH_ASKPASS`, `GCM_INTERACTIVE=never`, `GIT_SSH_COMMAND` with `BatchMode=yes`). A moved or private repository fails with a named error instead of an invisible credential prompt.

## Darwin SDK extraction safety

`xcross sdk install` reads `Xcode.xip`, an archive you downloaded, with pure-Dart xar, pbzx and cpio readers. Nothing from it is executed. Every entry is contained:

- An absolute path, or one that normalizes outside the SDK root, fails with `Unsafe SDK archive path: <entry>`.
- Symlinks are resolved inside the SDK. One that leaves it fails with `SDK symlink escapes the SDK` or `SDK symlink is outside the SDK`.
- Sources picked from the app bundle must stay inside it: `Xcode SDK source escapes the app`.

> [!IMPORTANT]
> The extracted SDK is Apple's. Don't redistribute it. Keep it out of public artifacts and review who can read your [CI caches](ci.md#caching).

## Network endpoints

| Endpoint                                                    | When                                                                          |
| ----------------------------------------------------------- | ----------------------------------------------------------------------------- |
| `gsa.apple.com`                                             | Apple ID sign-in and two-factor (`/grandslam/GsService2`, `/auth/verify/...`) |
| `developerservices2.apple.com`                              | certificates, devices, App IDs, profiles with an Apple ID                     |
| `api.appstoreconnect.apple.com`                             | the same with an App Store Connect API key                                    |
| `mac-ani.jkcoxson.com` or your `--anisette-url`             | anisette headers for Apple ID sign-in                                         |
| `storage.googleapis.com`                                    | Flutter engine artifacts                                                      |
| `github.com`, `api.github.com`, `raw.githubusercontent.com` | xcross releases, `gen_snapshot`, setup manifest and scripts                   |
| `repo.maven.apache.org`                                     | Kotlin/Native prebuilts                                                       |
| SwiftPM package hosts                                       | the dependencies your `Package.swift` and `Package.resolved` name             |
| your iPhone                                                 | install, tunnel and debug traffic, over USB or the local network              |

Apple traffic uses a client that adds Apple Inc. Root and Apple Root CA G3 to the trusted roots. Once engine artifacts, toolchains and profiles are cached, a run needs no network. See [Working offline](authentication.md#working-offline).

## Related

```cards
key | Authentication | Apple ID, API keys and anisette. | authentication.md
refresh | Updates | `xcross update` and verification. | updates.md
archive | Darwin SDK | Building the SDK from `Xcode.xip`. | darwin-sdk.md
settings | Configuration | Set tool and SDK paths. | configuration.md
```
