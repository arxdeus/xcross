---
title: Code signing policy
description: Who may sign the Windows release of xcross, what the signature covers and how to check it.
---

This page covers the Authenticode signature of xcross itself. For signing the iOS apps you build, see [Code signing](code-signing.md).

> [!NOTE]
> Windows releases through 2.4.2 have no Authenticode signatures. [Build provenance](installation.md#verify-a-release) covers every release, signed or not.

Free code signing provided by [SignPath.io](https://about.signpath.io), certificate by [SignPath Foundation](https://signpath.org).

## Team roles

| Role                     | Members                               |
| ------------------------ | ------------------------------------- |
| Committers and reviewers | [arxdeus](https://github.com/arxdeus) |
| Approvers                | [arxdeus](https://github.com/arxdeus) |

Changes from anyone else arrive as pull requests and are reviewed by a committer before they are merged. GitHub publishes the release without waiting for SignPath. Both Windows archives initially contain unsigned executables. After one approval covering both architectures, GitHub Actions verifies the signed files and replaces the Windows archives and checksums under the same tag. If signing fails or is declined, the unsigned files remain available.

Earlier downloads do not acquire a signature automatically. To get signed executables, download the archives again after signing. If a checksum changes during the switch, fetch both the archive and checksum again and verify them before use. Never ignore a mismatch.

## What is signed

| File                                  | Signed                                                                         |
| ------------------------------------- | ------------------------------------------------------------------------------ |
| `bin\xcross.exe`, `bin\xcrun.exe`     | yes, for x64 and ARM64                                                         |
| `lib\OpenAppleMacrosServer.exe`       | no, built from [OpenAppleMacros](https://github.com/xtool-org/OpenAppleMacros) |
| Swift and MSVC runtime DLLs in `lib\` | not by xcross, shipped as their publishers provide them                        |

GitHub-hosted runners build the executables from the tagged commit in [`release.yml`](https://github.com/arxdeus/xcross/blob/main/.github/workflows/release.yml). SignPath receives them only after all tests have passed.

## Check a signature

```powershell
Get-AuthenticodeSignature "$env:LOCALAPPDATA\xcross\bin\xcross.exe" | Format-List Status, SignerCertificate
```

A signed release reports `Valid` and names `SignPath Foundation` as the signer. Report a signed file that looks wrong in the [issue tracker](https://github.com/arxdeus/xcross/issues) or to [support@signpath.io](mailto:support@signpath.io).

## Privacy policy

xcross has no telemetry and the project operates no server that receives your data. It connects to other systems in these cases:

- **Commands you run.** Signing in, provisioning, resolving dependencies and downloading toolchains contact the services listed in [Network endpoints](security.md#network-endpoints).
- **Apple ID sign-in.** A remote anisette server, a third party, takes part in it. See [Anisette and third parties](security.md#anisette-and-third-parties) for what it sees and how to use your own.
- **Update check.** At most once a day, xcross asks GitHub for the latest release. Set `XCROSS_NO_UPDATE_CHECK=1` to turn it off. See [The new-release hint](updates.md#the-new-release-hint).

The privacy policies of [Apple](https://www.apple.com/legal/privacy/) and [GitHub](https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement) apply to those services.

## Uninstall

See [Uninstall](installation.md#uninstall).
