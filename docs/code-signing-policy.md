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

Changes from anyone else arrive as pull requests and are reviewed by a committer before they are merged. Only commits on protected `main` tagged for release can use the release signing policy. After all tests pass, GitHub Actions submits both Windows archives to SignPath in one request. An approver reviews and approves every release request by hand in SignPath. The workflow waits up to five hours for that, then verifies the signed executables and build provenance, and publishes the signed archives directly in the GitHub release. If signing fails or the request is denied or not approved in time, the release still publishes with unsigned Windows executables, which remain covered by build provenance attestations.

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
