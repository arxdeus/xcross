---
title: Distribution
description: Sign a release IPA with an Apple Distribution certificate and an App Store profile, then upload it to TestFlight from Linux or Windows.
---

Build, sign and upload from the same host. Distribution uses your team's real bundle id, an Apple Distribution certificate and an App Store provisioning profile. No device, `codesign`, zsign or macOS runner is involved.

```flow
key | API key | the team the app belongs to
package | Release build | the project's real bundle id
shield | Distribution identity | reused, imported or issued
lock | App Store profile | app and every extension
upload | App Store Connect | upload and wait for processing
play | TestFlight | finish compliance and testing setup
```

> [!IMPORTANT]
> This feature is unreleased. The provisioning and upload tests use simulated Apple responses. An xcross-built IPA signed externally has passed TestFlight ([#191](https://github.com/arxdeus/xcross/issues/191)), but that does not validate this new native distribution flow. Check a real upload before relying on it for a release.

## How this differs from Flutter on a Mac

|           | `flutter build ios` / `flutter build ipa`                                                                   | `xcross flutter build`                                                                                                         |
| --------- | ----------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------ |
| Signing   | Xcode signs with the team, certificate and profile from the Xcode project settings (`ios/Runner.xcodeproj`) | xcross ignores the Xcode signing settings and provisions through the App Store Connect API key saved by `xcross auth`          |
| Default   | `flutter build ipa` exports for the App Store (`--export-method app-store`)                                 | Unsigned, unless `--sign` (development) or `--export-method app-store` / `ad-hoc` is given                                     |
| Bundle id | Taken from the Xcode project                                                                                | The project's id for distribution. Development builds may use an `XCR-` prefixed id, see [Bundle identity](bundle-identity.md) |
| Upload    | Xcode, Transporter or `altool` on a Mac                                                                     | `xcross upload`, on any host                                                                                                   |

`--export-method` takes `development` (the default), `app-store` or `ad-hoc`. Flutter's `enterprise` method is not supported.

## Before you build

- A paid Apple Developer Program membership, and an App Store Connect API key for the **team that owns the app**. A key belongs to one team, so signing in with that team's issuer id selects it. An Apple ID session alone does not provision distribution signing. Creating distribution certificates and profiles needs access to Certificates, Identifiers & Profiles, which Apple grants to Admin and optionally to App Manager. A Developer-role key can upload builds but cannot create distribution certificates, so use an Admin or App Manager key.
- An explicit App ID matching the project's bundle id, or permission to register it. Distribution never changes the id to an `XCR-` prefixed one, even if development builds use one.
- An app record in App Store Connect with that same bundle id. Create it in Apps > New App before uploading. Registering an App ID does not create an app record.
- A release build and a new build number for each upload. Keep the version and build number consistent across the app and its extensions.
- The same toolchain and Darwin SDK as any other xcross build. See [Host setup](setup.md) and [Darwin SDK](darwin-sdk.md).

## Build and upload

Sign in with the API key belonging to the selected team:

```sh
xcross auth --issuer-id <issuer-uuid> --key-id <key-id> \
  --private-key AuthKey_<key-id>.p8
```

```sh tab="Flutter"
xcross flutter build --release --ipa --export-method app-store \
  --build-name 1.0.0 --build-number 42
```

```sh tab="Compose"
xcross compose build --configuration release --ipa --export-method app-store
```

`--export-method app-store` implies signing. Do not pass `--udid` or `--device-id`: App Store profiles have no device list. The first run issues a distribution identity if none is saved. Later runs reuse it. Every embedded extension receives its own profile, with the same certificate and distribution method as the app. Each extension's bundle id must be nested under the app's (`<app id>.<suffix>`), otherwise the build stops. The signer works on the `.app` xcross itself built. It cannot re-sign an `.ipa` produced elsewhere.

Upload the resulting file:

```sh
xcross upload build/xcross-ios/Runner.ipa
```

Use the path printed by your build, which may have a different app name. `xcross upload` looks up the App Store Connect app by bundle id, uploads the IPA through Apple's Build Uploads API and waits for the upload's processing verdict. Upload-processing errors fail the command. A `COMPLETE` upload is not a guarantee that the related build is ready in TestFlight.

| Option                | Default             | Meaning                                                                      |
| --------------------- | ------------------- | ---------------------------------------------------------------------------- |
| `--app-id <id>`       | lookup by bundle id | App Store Connect app id (letters and digits only)                           |
| `--no-wait`           | wait                | Return after committing the upload, before Apple's upload-processing verdict |
| `--timeout <minutes>` | `30`                | Maximum processing wait, a positive number                                   |
| `--dry-run`           | off                 | Inspect the IPA and look up the app, without uploading                       |

After upload acceptance, check the related build's processing status in App Store Connect. Finish export compliance and assign testers in TestFlight. External testing can require Beta App Review. If `ITSAppUsesNonExemptEncryption` is absent, the command prints a reminder to answer the export-compliance questions. Set that key only according to the encryption your app actually uses.

## Use an existing distribution certificate

A certificate downloaded from Apple does **not** contain its private key. You need both, usually exported together as a `.p12` by the person or system that created the certificate.

Convert a `.p12` into an unencrypted PEM in a private directory:

```sh
umask 077
openssl pkcs12 -in distribution.p12 -nodes -out identity.pem
xcross auth --import-distribution identity.pem
rm identity.pem
```

OpenSSL asks for the `.p12` password. Older `.p12` files may require `-legacy` with OpenSSL 3. The temporary PEM contains an unencrypted private key, so never commit it, upload it as a build artifact or print it in CI logs.

The import checks the key against the certificate and the certificate against the saved API key's team. Sign in with that team's API key first. A DER `.cer` and a separate PEM key can also be imported:

```sh
xcross auth --import-distribution distribution.cer --distribution-key key.pem
```

## Certificate safety

Distribution identities are separate from development identities. **xcross never revokes a distribution certificate**, including when Apple's quota is full. It reports the existing certificates and stops. Import an identity you already have, or have the team's administrator decide which certificate can safely be revoked in the Apple developer portal.

Keep a backup of the private key. `xcross auth clean` deletes local distribution keys along with the rest of the signing state, but it does not revoke the certificates at Apple. Re-import the identity before the next build rather than issuing another certificate.

Profiles created by another tool are left alone. xcross replaces only profiles of the same distribution method whose names carry its own prefix: `xcross App Store ` or `xcross Ad Hoc `.

## Ad Hoc distribution

```sh tab="Flutter"
xcross flutter build --release --ipa --export-method ad-hoc
```

```sh tab="Compose"
xcross compose build --configuration release --ipa --export-method ad-hoc
```

Ad Hoc uses the distribution certificate but includes all registered iOS devices in the profile. It is for direct installation on those devices, **not** TestFlight. No attached device or `--udid` is needed, but the team must already have at least one registered device.

## Capabilities and extensions

The profile is the authority for entitlements. Distribution signing uses its application identifier, team, production push environment and `get-task-allow: false`. Wildcard grants are replaced with the app's declared values, or omitted when unused.

For App Groups, attach the real groups to the app and extension App IDs in the developer portal first. The API key cannot create or attach them. Do not substitute a development-prefixed group for a shipping group's id. Check that the generated profiles grant every capability the app needs before release.

## CI

Do one distribution build locally, then export the saved identity:

```sh
bash ci/xcross-ci.sh export-signing-state > signing-state.b64
```

Store the contents as a secret and delete the local file. In every integration, upload requires the `app-store` export method and fails at the start otherwise, and it uploads only the `.ipa` written by the current build. The archive includes distribution and development identities, not the profiles. Profiles are reissued on each online build. Without this secret, each fresh runner issues another certificate until the team reaches Apple's quota.

```yaml tab="GitHub Actions"
- uses: arxdeus/xcross@v2
  with:
    export-method: app-store
    build-number: ${{ github.run_number }}
    upload: 'true'
    xcode-xip: ${{ secrets.XCODE_XIP_URL }}
    app-store-connect-key-id: ${{ secrets.APP_STORE_CONNECT_KEY_ID }}
    app-store-connect-issuer-id: ${{ secrets.APP_STORE_CONNECT_ISSUER_ID }}
    app-store-connect-private-key: ${{ secrets.APP_STORE_CONNECT_PRIVATE_KEY }}
    signing-state: ${{ secrets.XCROSS_SIGNING_STATE }}
```

```yaml tab="GitLab CI"
include:
  - component: $CI_SERVER_FQDN/arxdeus/xcross-ci/build@~latest
    inputs:
      export-method: app-store
      build-number: $CI_PIPELINE_IID
      upload: true
```

```ruby tab="fastlane"
lane :beta do
  xcross_setup(xcode_xip: ENV.fetch('XCODE_XIP_URL'))
  xcross_auth(signing_state: ENV.fetch('XCROSS_SIGNING_STATE'))
  xcross_flutter_build(configuration: 'release', export_method: 'app-store', build_number: ENV.fetch('BUILD_NUMBER'))
  xcross_upload
end

after_all do
  xcross_cleanup
end

error do
  xcross_cleanup
end
```

These examples also need Flutter or the Compose JDK installed before xcross, and the API-key secrets described in [CI/CD](ci.md). Use a release that includes distribution support, or the feature branch with its matching CLI. The stable `v2` action does not gain the feature until that release.
