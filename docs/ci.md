---
title: CI/CD
description: Build and sign iOS apps on Linux and Windows CI runners with the official xcross GitHub Action, GitLab CI/CD component and fastlane plugin.
---

xcross ships three official CI integrations. Each one installs a verified xcross release and the toolchain, extracts the Darwin SDK once and caches it, signs in, and runs `xcross flutter build`, `xcross compose build`, or `xcross swift build`. The output is a `.ipa` or `.app`, unsigned, development-signed or distribution-signed. An App Store IPA can also be uploaded to TestFlight.

> [!WARNING]
> **You are solely responsible for complying with [Apple’s SDK license](https://www.apple.com/legal/sla/docs/xcode.pdf).** It prohibits installing or using the iOS SDK on non-Apple-branded hardware. Check the hardware behind your CI runner before configuring the pipeline.

```cards
code | GitHub Action | `uses: arxdeus/xcross@v2`, Linux and Windows runners. | #github-actions
layers | GitLab component | `include: component:` or `include: remote:`, Linux runners. | #gitlab-ci
zap | fastlane plugin | `fastlane-plugin-xcross`: `xcross_setup`, `xcross_auth`, `xcross_flutter_build`, `xcross_compose_build`, `xcross_swift_build`. | #fastlane
```

```flow
download | Install | xcross release, SHA-256 checked
cpu | Toolchain | Swift + clang, lld, llvm
archive | Darwin SDK | from your `.xip`, cached
key | Sign in | API key + saved identity
package | Build | `.ipa` / `.app`
```

GitHub and GitLab share one driver, [`ci/xcross-ci.sh`](../ci/xcross-ci.sh), so they behave the same. Every step is an `xcross` command you can also run by hand.

> [!IMPORTANT]
> `sign: true` uses a **development** profile. Set `export-method: app-store` to sign a release IPA for TestFlight, and `upload: true` to send it to App Store Connect. `upload` requires `export-method: app-store` and uses only the `.ipa` written by the current build, never a stale one. No device UDID is needed. Save the distribution identity as a secret so fresh runners do not issue a new certificate every time. See [Distribution](distribution.md#ci).

## What every pipeline needs

| Secret                    | Why                                                                                                                                                                                                                                                                             |
| ------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Xcode `.xip` URL          | The Darwin SDK is extracted from it on the first run, then restored from the cache. Download links come from [xcodereleases.com](https://xcodereleases.com). Keep the URL secret. Check who can read the cached SDK before enabling caching.                                  |
| App Store Connect API key | Key id, issuer id and the `AuthKey_<id>.p8` contents. Only for signing. See [Authentication](authentication.md#app-store-connect-api-key).                                                                                                                                      |
| Signing state             | Your saved development or distribution certificate and private key. Strongly recommended for signing. See [below](#signing-identity).                                                                                                                                           |
| Device UDID               | Only for development signing: CI has no attached phone, so `--sign` needs `-u`. Distribution needs no device selector.                                                                                                                                                          |

For development signing, commit the `bundle_id` xcross saved in `pubspec.yaml` (or `xcross_project.yaml`) on your first local run, or set `bundle-id-mode`. Distribution always keeps the original bundle id. CI is never asked and otherwise falls back to the `XCR-` prefixed App ID. See [Bundle identity](bundle-identity.md).

## Signing identity

Each run on a fresh runner starts without xcross's certificate cache. Without it, xcross issues a **new** development certificate on every run. Once the team reaches Apple's certificate limit, xcross revokes every development certificate on the team to make room, and that includes your colleagues' certificates. Save the identity once and give it to every run:

```steps
Sign in locally | xcross auth --issuer-id <uuid> --key-id <id> --private-key AuthKey_<id>.p8 | Use the same API key as CI, so the account directory matches.
Sign one build | xcross flutter build --sign -u <UDID> | This issues the certificate once.
Export it | curl -fsSL https://raw.githubusercontent.com/arxdeus/xcross/main/ci/xcross-ci.sh \| bash -s export-signing-state > signing-state.b64 | Base64 of `signing/<account>/identity`.
Store it | | Save the file's contents as a secret named `XCROSS_SIGNING_STATE`, then delete the file.
```

The fastlane plugin does the same with `fastlane run xcross_export_signing_state`. The archive holds the certificate's private key, so treat it like one. Restores accept only `signing/`, `grandslam-session.json`, `local.key` and `anisette-state.json`, and refuse absolute paths, `..` and links.

When a run signs without a saved identity, the integrations print a warning.

<details>
<summary>Apple ID instead of an API key</summary>

An Apple ID login needs a password and a 2FA code, so CI cannot sign in itself. Sign in locally with machine binding turned off, then export: the session goes into the archive with the identity.

```sh
XCROSS_SESSION_BINDING=key-only xcross auth --apple-id you@example.com
xcross flutter build --sign -u <UDID>
curl -fsSL https://raw.githubusercontent.com/arxdeus/xcross/main/ci/xcross-ci.sh | bash -s export-signing-state
```

Restoring a session sets `XCROSS_SESSION_BINDING=key-only` for the job. A free account's profiles expire after 7 days and the session expires too, so prefer an API key on a paid team. See [Authentication](authentication.md).

</details>

## GitHub Actions

```yaml
jobs:
  ios:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v6
      - uses: subosito/flutter-action@v2
        with:
          channel: stable
      - id: xcross
        uses: arxdeus/xcross@v2
        with:
          mode: release
          build-number: ${{ github.run_number }}
          xcode-xip: ${{ secrets.XCODE_XIP_URL }}
          sign: true
          udid: ${{ vars.TEST_DEVICE_UDID }}
          app-store-connect-key-id: ${{ secrets.ASC_KEY_ID }}
          app-store-connect-issuer-id: ${{ secrets.ASC_ISSUER_ID }}
          app-store-connect-private-key: ${{ secrets.ASC_PRIVATE_KEY }}
          signing-state: ${{ secrets.XCROSS_SIGNING_STATE }}
      - uses: actions/upload-artifact@v4
        with:
          name: ios-app
          path: ${{ steps.xcross.outputs.ipa-path }}
```

Runs on `ubuntu-*` (x64 and arm64) and `windows-*` (x64 and ARM64) runners. Install Flutter before the action for Flutter, or JDK 21 for Compose (`actions/setup-java`). SwiftPM and native Xcode projects need only Swift and LLVM, which `toolchain: auto` installs for you. xcross publishes no macOS binary, and macOS runners have Xcode anyway.

The integrations ship with xcross itself, starting with the release after 2.2.0. The action installs the xcross release matching its own tag: `arxdeus/xcross@v2.3.0` runs xcross v2.3.0. The moving major tag `@v2` and a commit SHA install the latest release unless you set `xcross-version`.

<details>
<summary>All inputs</summary>

| Input                                                      | Default                   |                                                                                                                                   |
| ---------------------------------------------------------- | ------------------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| `working-directory`                                        | `.`                       | Project directory                                                                                                                 |
| `framework`                                                | `auto`                    | `auto`, `flutter`, `compose` or `swift` (`auto` detects `pubspec.yaml`, Gradle files, or `Package.swift` / `*.xcworkspace` / `*.xcodeproj` / `swift:` in `xcross_project.yaml`) |
| `mode`                                                     | `release`                 | Flutter `debug`, `profile`, `release`. Compose and Swift `debug`, `release`                                                       |
| `ipa`                                                      | `true`                    | `.ipa` instead of `.app`. Set `ipa: false` when `target-platform: simulator` (simulator builds only produce `.app` and fail if `--ipa` is passed) |
| `target-platform`                                          | `iphone`                  | `iphone` or `simulator` (set `ipa: false` when using `simulator`)                                                                 |
| `sign`                                                     | `false`                   | Sign with a development profile                                                                                                   |
| `udid`                                                     |                           | Device to sign for, required with `sign`                                                                                          |
| `export-method`                                            | `development`             | `app-store` (needs `mode: release`) or `ad-hoc` sign with a distribution identity and always package an `.ipa`. No `udid`         |
| `upload`                                                   | `false`                   | Run `xcross upload` on the `.ipa` the build just wrote. Requires `export-method: app-store`, otherwise the run fails at the start |
| `app-store-app-id`                                         |                           | App Store Connect app id for upload, looked up from the bundle id when empty                                                      |
| `upload-wait`                                              | `true`                    | Wait for Apple's upload-processing verdict and fail on its errors                                                                 |
| `upload-timeout`                                           | `30`                      | Minutes to wait for processing, a positive whole number                                                                           |
| `app-store-connect-key-id`, `-issuer-id`, `-private-key`   |                           | API key. The key as PEM or base64                                                                                                 |
| `app-store-connect-private-key-path`                       |                           | Path to the `.p8` instead of its contents                                                                                         |
| `signing-state`                                            |                           | Saved identity, see [Signing identity](#signing-identity)                                                                         |
| `bundle-id-mode`                                           |                           | `original` or `prefixed` (`XCROSS_BUNDLE_ID`)                                                                                     |
| `app-group`                                                |                           | Existing App Group (`XCROSS_APP_GROUP`)                                                                                           |
| `offline`                                                  | `false`                   | Sign from the saved identity and profiles only (`XCROSS_OFFLINE`)                                                                 |
| `target`, `flavor`, `build-name`, `build-number`           |                           | Flutter options                                                                                                                   |
| `dart-defines`, `dart-define-from-file`                    |                           | One per line                                                                                                                      |
| `split-debug-info`, `obfuscate`, `tree-shake-icons`, `pub` |                           | Flutter options                                                                                                                   |
| `bundle-id`, `app-name`, `entry`, `ios-app-dir`            |                           | Compose options (`bundle-id` and `app-name` also apply to Swift)                                                                  |
| `project`, `scheme`, `product`                             |                           | Swift / Xcode options (`--project`, `--scheme`, `--product`)                                                                      |
| `xcross-version`                                           | action tag, else `latest` | Release tag, `latest` or `preinstalled`                                                                                           |
| `verify-attestation`                                       | `true`                    | Also check the release's build provenance with `gh`                                                                               |
| `toolchain`                                                | `auto`                    | `skip` uses the runner's Swift and LLVM                                                                                           |
| `swift-version`                                            | `6.4.0`                   | The Darwin SDK is tied to it                                                                                                      |
| `xcode-xip`                                                |                           | `.xip` URL or path                                                                                                                |
| `sdk-cache`                                                | `true`                    | Cache the Darwin SDK with `actions/cache`                                                                                         |
| `sdk-revision` | inferred | Public Xcode build identifier, for example `27.0-beta-2`. Change it when the archive changes. |
| `sdk-cache-key`                                            | derived                   | Public override for the entire key and stamp, including `sdk-revision`                                                  |
| `verbose`                                                  | `false`                   | `xcross --verbose`                                                                                                                |
| `extra-args`                                               |                           | Extra build arguments, whitespace-separated                                                                                       |
| `github-token`                                             | `github.token`            | For `gh attestation verify` and GitHub API lookups                                                                                |

Outputs: `path`, `ipa-path`, `app-path`, `dsym-path`, `signed`, `bundle-id`, `export-method`, `upload-id`, `framework` (`flutter`, `compose` or `swift`), `xcross-version`, `sdk-cache-hit`. The build also writes a job summary.

</details>

> [!NOTE]
> Fork pull requests can read base-branch Actions caches even without repository secrets. This repository accepts public read access to the cached SDK. Set `sdk-cache: false` to skip SDK restore and save in this action only. It does not delete existing caches or disable the repository's separate SDK workflows. Never put a secret URL in `sdk-cache-key` or logs.

### Running CI in the xcross repository

For an open, non-draft fork PR targeting `main`, a maintainer with write access can approve SDK, iOS build and simulator checks by commenting exactly `/check <40hex>`. Replace `<40hex>` with the reviewed PR head SHA. A new head requires a new approval.

Push a `vX.Y.Z` tag on `main` to start one **Release xcross** run. Full CI and the Linux and Windows builds run in parallel on the tagged commit. Publication requires all three to pass and the tag to still point to that commit on protected `main`. Scheduled and manual Full CI runs are independent.

For read-only JSON diagnostics, authenticate `gh` and run `python3 .github/scripts/ci_run_report.py <run_id>` locally from the repository root. Add `--attempt N` to inspect an earlier attempt.

## GitLab CI

```yaml
include:
  - component: $CI_SERVER_FQDN/arxdeus/xcross-ci/build@~latest
    inputs:
      sign: true
      udid: 00008110-000A1B2C3D4E5F60
      build-number: $CI_PIPELINE_IID
```

Without the CI/CD Catalog, include the template from the xcross tag (GitLab 17.0+):

```yaml
include:
  - remote: https://raw.githubusercontent.com/arxdeus/xcross/v2.3.0/ci/gitlab/templates/build.yml
```

The component adds one job, `xcross-ios`, on a Linux runner. The default image is `ghcr.io/cirruslabs/flutter:stable`. For Compose, pass an image with JDK 21, such as `eclipse-temurin:21-jdk-noble`. For Swift / Xcode builds (`framework: swift` or `auto`), any supported Ubuntu/Debian base image works (`toolchain: auto` installs Swift and LLVM). Its defaults read these CI/CD variables: `XCODE_XIP_URL`, `APP_STORE_CONNECT_KEY_ID`, `APP_STORE_CONNECT_ISSUER_ID`, `APP_STORE_CONNECT_PRIVATE_KEY` (base64, or a File variable) and `XCROSS_CI_SIGNING_STATE` (base64, or a File variable). It also forwards `project`, `scheme`, `product`, `bundle-id` and `app-name` for Swift/Xcode builds.

The Darwin SDK is cached under the project, at `.xcross-ci/config/xcross/swift-sdks/`. Credentials never go into a cache or artifact: `after_script` deletes them. The `.ipa` or `.app` is uploaded as an artifact, and later jobs get `XCROSS_OUTPUT_PATH`, `XCROSS_OUTPUT_IPA_PATH`, `XCROSS_OUTPUT_APP_PATH`, `XCROSS_OUTPUT_BUNDLE_ID`, `XCROSS_OUTPUT_FRAMEWORK` and `XCROSS_OUTPUT_SIGNED` through a dotenv report. Set `ipa: false` alongside `target-platform: simulator` so simulator builds output `.app` instead of failing on `--ipa`. Every input is listed in [`ci/gitlab/README.md`](../ci/gitlab/README.md).

## fastlane

```ruby
# Gemfile
gem "fastlane-plugin-xcross"
```

```ruby
lane :ios_dev do
  xcross_setup(xcode_xip: ENV["XCODE_XIP_URL"], host_setup: true)
  app_store_connect_api_key(
    key_id: ENV["ASC_KEY_ID"],
    issuer_id: ENV["ASC_ISSUER_ID"],
    key_content: ENV["ASC_PRIVATE_KEY"],
    is_key_content_base64: true
  )
  xcross_flutter_build(
    configuration: "release",
    sign: true,
    udid: ENV["TEST_DEVICE_UDID"],
    signing_state: ENV["XCROSS_SIGNING_STATE"]
  )
  # IPA_OUTPUT_PATH is set, so the next actions find the .ipa.
  firebase_app_distribution(groups: "internal")
end
```

| Action                        | Does                                                                                                                                                        |
| ----------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `xcross_setup`                | Installs a verified xcross release and, on Linux, the pinned Swift. Optionally runs `xcross setup --yes` and `xcross sdk install`                           |
| `xcross_auth`                 | `xcross auth` with an API key: the `app_store_connect_api_key` lane value, a key JSON file, or explicit options. Restores a `signing_state`                 |
| `xcross_flutter_build`        | Runs `xcross flutter build` with Flutter options                                                                                                             |
| `xcross_compose_build`        | Runs `xcross compose build` with Compose options                                                                                                             |
| `xcross_swift_build`          | Runs `xcross swift build` with Swift / Xcode options (`project`, `scheme`, `product`, `bundle_id`, `app_name`, `configuration`, etc.)                        |
| `xcross_export_signing_state` | Packs the identity for a CI secret, run locally                                                                                                             |
| `xcross_cleanup`              | `xcross auth clean` and deletes the key files, for `after_all` and `error`                                                                                  |
| `xcross_upload`               | Uploads `IPA_OUTPUT_PATH` to App Store Connect and waits for processing                                                                                     |

All three build actions expose the same lane outputs, including `XCROSS_OUTPUT_PATH`, `IPA_OUTPUT_PATH` and `DSYM_OUTPUT_PATH`. Pass `ipa: false` when building with `target_platform: "simulator"` since `ipa` defaults to `true`.

For TestFlight, sign and upload without a Mac:

```ruby
lane :beta do
  xcross_flutter_build(configuration: "release", export_method: "app-store", build_number: ENV["BUILD_NUMBER"])
  xcross_upload
end
```

Restore the saved distribution identity through `xcross_auth` first, and call `xcross_cleanup` in `after_all` and `error`. See [Distribution](distribution.md#ci).

The plugin source and every option are in [`ci/fastlane`](../ci/fastlane/README.md).

## Caching

```matrix
 | Cache key | Size
Darwin SDK | OS, CPU, Swift, xcross, Xcode revision | a few GB
xcross release | version | small
Swift toolchain (Linux) | Swift version | about 1 GB
```

Set `sdk-revision` (GitLab or shell: `XCROSS_SDK_REVISION`) to a public build label, never a secret or URL. Without it, the driver recognizes versioned filenames such as `Xcode_27.0.xip` and ignores URL directories, queries and fragments. For opaque links, `Xcode.xip` or `Xcode.app`, GitHub skips restore and save and the driver reinstalls from the supplied source even after a GitLab cache restore. A custom `sdk-cache-key` (`XCROSS_SDK_CACHE_KEY`) overrides this behavior. Rotate custom keys yourself for every SDK or toolchain change.

The SDK is patched for one Swift toolchain (see [Darwin SDK](darwin-sdk.md#swift-pairing)), so its key includes the Swift and xcross versions. GitLab's cache key is fixed, so the SDK carries a stamp of what it was built for, and a stale one is rebuilt whenever a `.xip` is available. To force a rebuild, change `sdk-cache-key` or delete the cache.

## Without the integrations

The driver runs anywhere bash does. Each subcommand reads `XCROSS_*` variables and exports what later steps need to `$XCROSS_CI_HOME/env.sh`:

```sh
curl -fsSLO https://raw.githubusercontent.com/arxdeus/xcross/v2.3.0/ci/xcross-ci.sh
export XCROSS_CI_HOME="$PWD/.xcross-ci"
set -e
bash xcross-ci.sh install-xcross
. .xcross-ci/env.sh
bash xcross-ci.sh install-toolchain
. .xcross-ci/env.sh
XCROSS_XCODE_XIP="$XCODE_XIP_URL" bash xcross-ci.sh darwin-sdk
XCROSS_MODE=release bash xcross-ci.sh build
```

`bash xcross-ci.sh --help` lists every variable. `XCROSS_RELEASES_URL` points the download at a mirror for runners without GitHub access.

## Related

```cards
key | Authentication | API keys and saved sessions. | authentication.md
shield | Code signing | Development profiles and the certificate cache. | code-signing.md
archive | Darwin SDK | What the `.xip` becomes and why it is tied to Swift. | darwin-sdk.md
package | flutter build | Every build flag the integrations pass through. | flutter-build.md
code | Swift & Xcode | Native Xcode and SwiftPM CI options (`project`, `scheme`, `product`). | swift.md
```
