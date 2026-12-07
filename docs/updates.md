---
title: Updates
description: Update xcross in one command, with every archive checksum-verified and every install rolled back if anything fails.
---

`xcross update` replaces the installed binary with a newer release, verified before a single file is touched. You can also pin a tag, or build a branch or commit from source with the same atomic install path.

```flow
eye | Look up | latest release tag
download | Download | archive + `SHA256SUMS.txt`
shield | Verify | SHA-256 before extract
refresh | Swap | atomic, with rollback
check | Self-test | new binary reports its version
```

## Usage

```sh
xcross --version          # what you are running
xcross update --check     # what the latest release is
xcross update             # download, verify, and swap it in
```

| Flag          |                                                                  |
| ------------- | ---------------------------------------------------------------- |
| `--check`     | Report the target version or resolved git ref without installing |
| `--ref <ref>` | Install a release tag, branch, or full 40-character commit SHA   |
| `--force`     | Reinstall even when the running version is already current       |
| `-y`, `--yes` | Skip the confirmation prompt                                     |

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross update</div>

```text
Checking latest release
Release  2.1.3 (installed: 2.1.2)
Asset    xcross-linux-x64.tar.gz
Update xcross to 2.1.3? [y/N] y
Download release archive
Download checksum manifest
Verify archive
Extract release bundle
Install release
Verify installed release
Updated xcross to 2.1.3
```

</div>

Without a terminal there is nobody to ask, so running `xcross update` counts as consent. When the installed version is current, it prints `xcross <version> is already the latest` and exits.

## Release channels

```matrix
Channel | Command | What installs
Latest release | `xcross update` | verified release archive
Pinned release | `xcross update --ref 2.1.0` | verified archive of that tag
Branch | `xcross update --ref main` | built from source at the branch tip
Commit | `xcross update --ref <40-char sha>` | built from source at that commit
```

`<ref>` may also be a full ref such as `refs/tags/1.2.0` or `refs/heads/main`. If a tag and a branch share a short name, the exact tag wins.

```sh
xcross update --check --ref refs/heads/main   # report ref kind + commit, install nothing
```

Branch and commit installs report the normalized ref, for example `xcross main (unreleased build)`. Running `xcross update` from any unreleased build always returns to the latest official release.

<details>
<summary>How a source ref is built</summary>

xcross clones the official `arxdeus/xcross` repository into temporary storage, fetches the exact commit, runs `dart pub get` and the shared `tool/build_xcross.dart` wrapper, then installs the bundle through the same swap and rollback path as a release. The temporary checkout is deleted whether the install succeeds or fails. Source refs need both `git` and `dart` on `PATH`.

</details>

## How verification works

```steps
Look up the tag | | GitHub REST API first, then the `releases/latest` redirect, which needs no API quota.
Download into a temp dir | | The platform archive and the release's `SHA256SUMS.txt`.
Check the digest | | The archive must be listed exactly once. A mismatch or a missing line aborts with nothing touched.
Extract safely | | A damaged archive is refused instead of half-extracted. `bin/xcross` and `lib/` must be present.
Swap atomically | | `bin/xcross`, `bin/xcrun` and every `lib/` file are replaced by rename inside their own directory.
Run the new binary | | It must report the expected `xcross <version>`. Otherwise the previous version is restored.
```

After an update xcross also refreshes cached [setup scripts](configuration.md#setup). A failure there is only a warning.

> [!NOTE]
> Only binaries installed by `install.sh` or `install.ps1` can self-update. A build run from a source checkout fails with `update only works on a binary installed by install.sh or install.ps1`.

### Permissions

On Linux a system-wide install (`/usr/local/...`) prompts for `sudo`. On Windows a machine-wide install needs an Administrator terminal. Old backups from a replaced binary are swept after later commands.

## Verifying a release manually

Every release archive is built by `release.yml` and carries a SLSA build provenance attestation binding the archive's digest to the commit it was built from. The release job refuses to publish an artifact whose provenance does not match.

```sh tab="Provenance"
gh attestation verify xcross-linux-x64.tar.gz \
  --repo arxdeus/xcross \
  --signer-workflow arxdeus/xcross/.github/workflows/release.yml \
  --source-digest <commit-sha-from-the-release-notes>
```

```sh tab="Checksum (Linux)"
sha256sum -c --ignore-missing SHA256SUMS.txt
```

```powershell tab="Checksum (Windows)"
(Get-FileHash .\xcross-windows-x64.zip -Algorithm SHA256).Hash
```

Each archive also has a `.sha256` sidecar for plain integrity checks.

## The new-release hint

Other commands print `update available: <tag> (run 'xcross update')` when a newer release exists. The hint is read from a cache, so it never costs network time on the command you ran.

```cards
refresh | Once a day | The cache in `<config>/xcross/update_check.json` is refreshed at most every 24 hours, after the command finishes.
zap | 1.5 s cap | The refresh gives up after 1.5 seconds and never changes the exit code.
lock | Off when it should be | Off with `XCROSS_NO_UPDATE_CHECK`, `CI`, `SUDO_USER`, no terminal, unreleased builds, `completion` and `flutter dap`.
```

`GITHUB_TOKEN`, when set, is sent to the GitHub API to raise the 60 per hour anonymous rate limit. It is never forwarded on a redirect.

## Troubleshooting

<details>
<summary><code>could not determine the latest xcross release</code></summary>

Both the API and the redirect failed. Check the network, or set `GITHUB_TOKEN` if you share an IP that hit the rate limit.

</details>

<details>
<summary><code>SHA256SUMS.txt has no entry for ...; refusing to install</code></summary>

The release is missing your platform's archive, or the download was tampered with. Nothing was changed. Retry later or pin an earlier tag with `--ref`.

</details>

<details>
<summary><code>unrecognised xcross installation</code></summary>

xcross expects its bundled `lib/` next to `bin/`. Reinstall with `install.sh` or `install.ps1`, then retry.

</details>

<details>
<summary>"Native libraries are missing; reinstalling"</summary>

The `lib/` payload is incomplete. `xcross update` reinstalls the latest release even if the version is already current.

</details>

## Related

```cards
download | Installation | `install.sh`, `install.ps1` and pinned versions. | installation.md
code | Environment variables | `XCROSS_NO_UPDATE_CHECK`, `GITHUB_TOKEN`. | environment-variables.md
code | CLI reference | Every command and flag. | cli.md
shield | Security | How releases and signing are protected. | security.md
```
