# xcross GitLab CI/CD component

Build and sign Flutter, Compose Multiplatform, and Swift/Xcode iOS apps on
GitLab's Linux runners with [xcross](https://github.com/arxdeus/xcross). No Mac,
no Xcode.

The component adds one job that:

1. installs a verified xcross release,
2. installs the pinned Swift toolchain and clang, lld and llvm
   (`xcross setup --yes`),
3. extracts the Darwin SDK from your Xcode `.xip` once and caches it,
4. signs in with an App Store Connect API key and restores your saved signing
   identity,
5. runs `xcross flutter build`, `xcross compose build`, or `xcross swift build`,
6. uploads the `.ipa` / `.app` (including `build/xcross-ios-simulator/*.app` and `build/xcross-ios/simulator/*.app` for simulator builds) as a job artifact and exposes its path to later jobs as `XCROSS_OUTPUT_*` variables (dotenv report).

## Usage

From the CI/CD Catalog:

```yaml
include:
  - component: $CI_SERVER_FQDN/arxdeus/xcross-ci/build@~latest
    inputs:
      mode: release
```

Pin a version with `build@2.3.0` instead of `~latest`. Without the catalog,
include the template straight from an xcross release tag (2.3.0 or later,
GitLab 17.0+):

```yaml
include:
  - remote: https://raw.githubusercontent.com/arxdeus/xcross/v2.3.0/ci/gitlab/templates/build.yml
    inputs:
      mode: release
```

### Signed development build

```yaml
include:
  - component: $CI_SERVER_FQDN/arxdeus/xcross-ci/build@~latest
    inputs:
      sign: true
      udid: 00008110-000A1B2C3D4E5F60
      bundle-id-mode: original
      build-number: $CI_PIPELINE_IID

install-on-device:
  stage: deploy
  needs: [xcross-ios]
  script:
    - echo "Signed as $XCROSS_OUTPUT_BUNDLE_ID: $XCROSS_OUTPUT_IPA_PATH"
```

### Compose Multiplatform

```yaml
include:
  - component: $CI_SERVER_FQDN/arxdeus/xcross-ci/build@~latest
    inputs:
      image: eclipse-temurin:21-jdk-noble
      framework: compose
      working-directory: composeApp
```

### Swift / Xcode

```yaml
include:
  - component: $CI_SERVER_FQDN/arxdeus/xcross-ci/build@~latest
    inputs:
      image: ubuntu:24.04
      framework: swift
      project: MyApp.xcworkspace
      scheme: MyApp
```

For simulator builds, pass `target-platform: simulator` and `ipa: false` (`ipa` defaults to `true`, and simulator builds only produce `.app` bundles at `build/xcross-ios/simulator/*.app` for Swift or `build/xcross-ios-simulator/*.app` for Flutter).

## CI/CD variables

Set these under **Settings › CI/CD › Variables**, protected and masked:

| Variable | |
|---|---|
| `XCODE_XIP_URL` | Direct download URL of an Xcode `.xip` ([xcodereleases.com](https://xcodereleases.com)). Only read when the cached SDK is missing. Never commit it: the Apple license forbids redistributing Xcode or the extracted SDK. |
| `APP_STORE_CONNECT_KEY_ID` | App Store Connect API key id |
| `APP_STORE_CONNECT_ISSUER_ID` | Issuer id |
| `APP_STORE_CONNECT_PRIVATE_KEY` | `AuthKey_<id>.p8` as base64 (maskable), or a **File** variable |
| `XCROSS_CI_SIGNING_STATE` | Saved signing identity, base64 or a **File** variable. See below |

Every input can also be set directly, for example
`app-store-connect-key-id: $MY_KEY_ID`.

### Signing identity

Without a saved identity, every pipeline makes xcross issue a **new**
development certificate. When the team reaches Apple's certificate limit,
xcross revokes every development certificate on the team to make room. Save
the identity once and pass it to every run:

```sh
# On your machine, with the same API key CI uses:
xcross auth --issuer-id <uuid> --key-id <id> --private-key AuthKey_<id>.p8
xcross flutter build --sign -u <UDID>      # issues the certificate once
curl -fsSL https://raw.githubusercontent.com/arxdeus/xcross/main/ci/xcross-ci.sh |
  bash -s export-signing-state > signing-state.b64
```

Store `signing-state.b64` as `XCROSS_CI_SIGNING_STATE` and delete the file.
It holds a private key.

## Inputs

| Input | Default | |
|---|---|---|
| `job-name` | `xcross-ios` | Job name |
| `stage` | `build` | Stage |
| `image` | `ghcr.io/cirruslabs/flutter:stable` | Ubuntu 22.04/24.04 or Debian 12 based image with Flutter, JDK 21 for Compose, or any Ubuntu/Debian base image for Swift (`toolchain: auto` installs Swift and LLVM). Root or passwordless sudo |
| `working-directory` | `.` | Project directory |
| `framework` | `auto` | `auto`, `flutter`, `compose` or `swift` |
| `mode` | `release` | Flutter `debug` / `profile` / `release`, Compose and Swift `debug` / `release` |
| `ipa` | `true` | `.ipa` instead of `.app`. Set `ipa: false` when `target-platform: simulator` (simulator builds only produce `.app` and fail with `ipa: true`) |
| `target-platform` | `iphone` | `iphone` or `simulator` (set `ipa: false` with `simulator`; Compose is macOS-only, Swift works on Linux too) |
| `sign` | `false` | Sign with a development profile |
| `udid` | | Registered device to sign for, required with `sign` |
| `export-method` | `development` | `app-store` signs for TestFlight and the App Store (needs `mode: release`), `ad-hoc` for every registered device. Both always sign an `.ipa` |
| `upload` | `false` | Upload the `.ipa` to App Store Connect with `xcross upload`. Needs `export-method: app-store`; any other method fails before the build |
| `app-store-app-id` | | App Store Connect app id, looked up from the bundle id when empty |
| `upload-wait`, `upload-timeout` | `true`, `30` | Wait for App Store Connect processing; the timeout is a positive whole number of minutes |
| `bundle-id-mode` | | `original` or `prefixed` App ID |
| `app-group` | | Existing App Group for extensions |
| `app-store-connect-key-id` | `$APP_STORE_CONNECT_KEY_ID` | |
| `app-store-connect-issuer-id` | `$APP_STORE_CONNECT_ISSUER_ID` | |
| `app-store-connect-private-key` | `$APP_STORE_CONNECT_PRIVATE_KEY` | PEM, base64 or a File variable |
| `signing-state` | `$XCROSS_CI_SIGNING_STATE` | base64 or a File variable |
| `xcode-xip` | `$XCODE_XIP_URL` | URL or path |
| `target`, `flavor`, `build-name`, `build-number`, `dart-defines`, `split-debug-info`, `obfuscate` | | Flutter options |
| `bundle-id`, `app-name` | | Compose and Swift options (bundle identifier and product name overrides) |
| `project`, `scheme`, `product` | | Swift / Xcode options (`--project`, `--scheme`, `--product`) |
| `xcross-version` | `latest` | Release tag |
| `ci-ref` | | Ref to fetch `ci/xcross-ci.sh` from, default the release tag |
| `swift-version` | `6.4.0` | The Darwin SDK is tied to it |
| `toolchain` | `auto` | `skip` uses the image's Swift and LLVM |
| `verbose` | `false` | `xcross --verbose` |
| `extra-args` | | Extra build arguments, whitespace-separated |
| `artifact-expire-in` | `1 week` | Artifact retention |

Override anything else, such as `tags` or `rules`, by declaring the job again
after the `include`:

```yaml
xcross-ios:
  tags: [saas-linux-large-amd64]
  rules:
    - if: $CI_COMMIT_TAG
```

## Outputs

Later jobs that `needs` the build job get:

| Variable | |
|---|---|
| `XCROSS_OUTPUT_PATH` | The `.ipa` or `.app` (including `build/xcross-ios-simulator/*.app` and `build/xcross-ios/simulator/*.app` for simulator builds) |
| `XCROSS_OUTPUT_IPA_PATH` / `XCROSS_OUTPUT_APP_PATH` | The same, by kind |
| `XCROSS_OUTPUT_DSYM_PATH` | dSYM, profile and release |
| `XCROSS_OUTPUT_SIGNED` | `true` or `false` |
| `XCROSS_OUTPUT_BUNDLE_ID` | Bundle id it was signed as |
| `XCROSS_OUTPUT_EXPORT_METHOD` | `development`, `app-store` or `ad-hoc` |
| `XCROSS_OUTPUT_FRAMEWORK` | `flutter`, `compose` or `swift` |
| `XCROSS_OUTPUT_UPLOAD_ID` | App Store Connect upload id, with `upload` |
| `XCROSS_OUTPUT_XCROSS_VERSION` | xcross release used |

## Supply chain

The job downloads `ci/xcross-ci.sh` from the xcross release tag it installs
(`ci-ref` overrides it) and the xcross binary after checking its SHA-256. For
reproducible pipelines pin `xcross-version` to a full tag such as `v2.3.0`
rather than `latest`, and pin `include: remote:` with `integrity:`
(GitLab 17.9+).

## TestFlight and the App Store

```yaml
include:
  - component: $CI_SERVER_FQDN/arxdeus/xcross-ci/build@~latest
    inputs:
      export-method: app-store
      build-number: $CI_PIPELINE_IID
      upload: true
```

`export-method: app-store` signs with an Apple Distribution certificate and an
App Store profile for your real bundle id, and `upload: true` sends the `.ipa`
to TestFlight. The app record must already exist in App Store Connect, and
every upload needs a new build number. Save the distribution certificate in
`XCROSS_CI_SIGNING_STATE` (export it after one local
`xcross flutter build --release --ipa --export-method app-store`): Apple allows
only a few per team and xcross never revokes them. See
[Distribution](https://xcross.sh/docs/distribution).

Without `export-method`, `sign: true` signs with a development profile that
installs on the devices registered on your team.

## Publishing (maintainers)

`ci/gitlab` of [arxdeus/xcross](https://github.com/arxdeus/xcross) is the
root of the GitLab catalog project. Mirror it on each xcross release and push
the release tag there without the `v` prefix; its `.gitlab-ci.yml` creates
the GitLab release that publishes the component version.

Full documentation: <https://xcross.sh/docs/ci>
