<!--
Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
xcross: https://github.com/arxdeus/xcross
SPDX-License-Identifier: AGPL-3.0-only
-->

# fastlane-plugin-xcross

Official [fastlane](https://fastlane.tools) plugin for [xcross](https://github.com/arxdeus/xcross). It builds and signs Flutter, Compose Multiplatform, and Swift/Xcode iOS apps on **Linux and Windows** (and macOS with a local xcross build), so iOS lanes can run on ordinary CI runners.

```ruby
# fastlane/Pluginfile
gem "fastlane-plugin-xcross", git: "https://github.com/arxdeus/xcross", glob: "ci/fastlane/*.gemspec"
```

Then `bundle install` (or `fastlane install_plugins`).

## Actions

| Action | Does |
|---|---|
| `xcross_setup` | Download the xcross release for this host, verify its SHA-256, put it on `PATH`. Optionally run `xcross setup --yes` and install the Darwin SDK from an Xcode `.xip` |
| `xcross_auth` | Sign in with an App Store Connect API key and restore a persisted signing identity |
| `xcross_export_signing_state` | Run **locally** once: export the signing identity as base64 for a CI secret |
| `xcross_flutter_build` | Run `xcross flutter build`, unsigned or signed, and expose the `.ipa`/`.app` to later actions |
| `xcross_compose_build` | Run `xcross compose build`, unsigned or signed, and expose the `.ipa`/`.app` to later actions |
| `xcross_swift_build` | Run `xcross swift build`, unsigned or signed, and expose the `.ipa`/`.app` to later actions |
| `xcross_upload` | `xcross upload`: send a signed `.ipa` to App Store Connect / TestFlight through Apple's Build Uploads API (no Xcode, altool or Transporter) |
| `xcross_cleanup` | `xcross auth clean` and delete the `.p8` keys and scratch state. Use in `after_all` / `error` |

Every action calls the `xcross` CLI with an argv array (no shell). The binary is `xcross_path:`, else `ENV["XCROSS_PATH"]` (set by `xcross_setup`), else `xcross` on `PATH`.

## Quick start

```ruby
lane :ios_build do
  xcross_setup(host_setup: true, xcode_xip: ENV["XCODE_XIP_URL"])
  xcross_flutter_build(configuration: "release", build_number: ENV["CI_PIPELINE_IID"]) # unsigned .ipa
end
```

For Compose Multiplatform, call `xcross_compose_build(project_dir: "path/to/gradle-root", configuration: "release")` instead. For Swift/Xcode iOS apps (`Package.swift`, `xtool.yml`, `.xcodeproj`, or `.xcworkspace`), call `xcross_swift_build(configuration: "release")`.

Signed development build for one registered device:

```ruby
lane :ios_dev do
  xcross_setup
  app_store_connect_api_key(
    key_id: ENV["ASC_KEY_ID"],
    issuer_id: ENV["ASC_ISSUER_ID"],
    key_content: ENV["ASC_KEY_P8_BASE64"],
    is_key_content_base64: true
  )
  xcross_auth(signing_state: ENV["XCROSS_SIGNING_STATE"])
  xcross_flutter_build(sign: true, udid: ENV["TEST_DEVICE_UDID"])
  firebase_app_distribution(app: ENV["FIREBASE_IOS_APP"]) # picks up IPA_OUTPUT_PATH
end

# Always remove credentials, also when a lane fails.
after_all { |_lane| xcross_cleanup }
error { |_lane, _exception| xcross_cleanup }
```

Either build action (`xcross_flutter_build`, `xcross_compose_build`, or `xcross_swift_build`) with `sign: true` and no credentials signs in with the key `app_store_connect_api_key` put in the lane context, so the explicit `xcross_auth` above is only needed for `signing_state`. Flutter `--dart-define` values are shown as `KEY=***` in the log.

## Persist the signing identity (read this)

Without a persisted signing identity, **every CI run makes xcross mint a new development certificate**. Apple caps development certificates per team, and when the cap is hit (HTTP 409) xcross revokes **every** development certificate on the team to make room, which breaks other machines and developers.

Export the identity once on a machine that has already signed (after `xcross auth` and one `--sign` build or `run`):

```sh
fastlane run xcross_export_signing_state output_path:xcross-signing.b64
```

Store the file content as a masked CI secret (e.g. `XCROSS_SIGNING_STATE`) and pass it as `signing_state:`. The archive holds `signing/*/identity` and `signing/*/distribution/identity` (identities only, never profiles) plus `grandslam-session.json`, `local.key` and `anisette-state.json` when present. It contains **private keys**.

Restore is strict: only `signing/...` and those three root files are accepted. Absolute paths, `..`, symlinks, hardlinks and any other entry abort the restore before anything is written. When an Apple ID session (`grandslam-session.json`) is restored, the plugin sets `XCROSS_SESSION_BINDING=key-only`. An Apple ID session is only portable if it was created with `XCROSS_SESSION_BINDING=key-only xcross auth ...`. API keys need no session at all and are the recommended CI credential.

`xcross_auth` and the build actions warn when signing in for development with an API key and no `signing_state`.

## App Store / TestFlight

`export_method: "app-store"` signs the `.ipa` with an Apple Distribution identity and an App Store profile, and `xcross_upload` sends it to App Store Connect. Everything runs on a Linux or Windows runner.

```ruby
lane :ios_testflight do
  xcross_setup
  app_store_connect_api_key(
    key_id: ENV["ASC_KEY_ID"],
    issuer_id: ENV["ASC_ISSUER_ID"],
    key_content: ENV["ASC_KEY_P8_BASE64"],
    is_key_content_base64: true
  )
  xcross_auth(signing_state: ENV["XCROSS_SIGNING_STATE"])
  xcross_flutter_build(configuration: "release", export_method: "app-store", build_number: ENV["CI_PIPELINE_IID"])
  xcross_upload # uploads the .ipa and waits until Apple has processed it
end

after_all { |_lane| xcross_cleanup }
error { |_lane, _exception| xcross_cleanup }
```

- The app record must already exist in App Store Connect with the same bundle id. The API cannot create it.
- Creating the Apple Distribution certificate needs an API key with the **Admin** role. Once the identity is exported with `xcross_export_signing_state` and restored through `signing_state`, **App Manager** is enough, also for the upload.
- Apple allows only a few distribution certificates per team and xcross never revokes them. The build actions warn when no distribution identity is present and a new certificate will be issued: export it once and keep it in `XCROSS_SIGNING_STATE`.
- Every upload needs a build number higher than the previous upload of the same version. Set it with `build_number` for Flutter or in your iOS project's build settings / `xtool.yml` for Compose and Swift.
- `export_method: "ad-hoc"` signs for the devices registered to the team instead.

Development-signed builds (`sign: true`) install only on devices registered to the team and are rejected by TestFlight.

## xcross_setup

| Option | Default | |
|---|---|---|
| `version` | `latest` | Release tag (`v2.2.0` or `2.2.0`), a major (`v2` / `2` = newest `v2.x.y`, via the GitHub API with `GH_TOKEN`/`GITHUB_TOKEN` when set), `latest`, or `preinstalled` to only check `xcross --version` |
| `install_dir` | `~/.xcross-ci/xcross` | Extract here, `bin/` is prepended to `PATH` |
| `host_setup` | `false` | Run `xcross setup --yes` with `XCROSS_CONFIG` pointed at a scratch file seeded with `{}` (`~/.xcross-ci/setup-config.yaml`: xcross only records toolchains into an existing config, and any real config switches xcross to declarative mode), then prepend the recorded `toolchains.llvm` dirs and `~/.local/bin` to `PATH` |
| `swift_version` | `6.4.0` | Linux: if `swift --version` is not this release, download it from swift.org, verify the `.sig` with gpg against swift.org's keys, extract to `~/.xcross-ci/swift-<ver>` and prepend `usr/bin`. Ubuntu 22.04/24.04+, Debian 12/13, Fedora, RHEL/Rocky/Alma 9, Amazon Linux 2, x64 and arm64. Windows: exported as `XCROSS_SWIFT_VERSION` for `xcross setup`. macOS: ignored. `skip` disables |
| `xcode_xip` | | Local path or https URL to an Xcode `.xip`, for `xcross sdk install`. Must start with `xar!`. Downloads are deleted afterwards |
| `force_sdk` | `false` | Reinstall even when `<config>/swift-sdks/xcross-darwin.artifactbundle` exists |
| `xcross_path` | | Binary for `preinstalled` |

Assets are `xcross-<linux|windows>-<x64|arm64>.<tar.gz|zip>` with a `.sha256` file that is verified before extraction. There is no macOS asset: build with `./install.sh --local` and use `version: "preinstalled"`. The config dir is `%APPDATA%\xcross` on Windows, else `${XDG_CONFIG_HOME:-~/.config}/xcross`.

## xcross_auth

| Option | |
|---|---|
| `api_key` | fastlane API key hash (`key_id`, `issuer_id`, `key`, `is_key_content_base64`). Defaults to the one set by `app_store_connect_api_key` |
| `api_key_path` | fastlane API key JSON file |
| `key_id`, `issuer_id`, `key_filepath` / `key_content`, `is_key_content_base64` | Individual fields |
| `signing_state` | base64 of the `.tar.gz`, or a path to the `.tar.gz` or to a base64 file. Usable alone |

The `.p8` is written to `~/.xcross-ci/AuthKey_<key_id>.p8` with mode `0600` and kept, because xcross stores its absolute path. Then `xcross auth --issuer-id … --key-id … --private-key …` runs.

## xcross_export_signing_state

| Option | |
|---|---|
| `output_path` | Write the base64 here (mode `0600`). Without it the base64 is printed |
| `config_dir` | Override the xcross config dir |

## xcross_cleanup

Runs `xcross auth clean` (a missing xcross is not an error), then deletes `~/.xcross-ci/AuthKey_*.p8`, the sign-in record written by `xcross_auth` and the setup scratch config. Option: `xcross_path`. Put it in `after_all` and `error` on shared or persistent runners.

## Build options

Shared by `xcross_flutter_build`, `xcross_compose_build`, and `xcross_swift_build`:

| Option | Default | |
|---|---|---|
| `project_dir` | `.` | Project root, the build runs there |
| `configuration` | `release` | `debug` or `release`, also `profile` for Flutter |
| `ipa` | `true` | `.ipa` instead of `.app`. Set `ipa: false` when `target_platform: "simulator"` (simulator builds only produce `.app` and fail if `--ipa` is passed) |
| `export_method` | `development` | `app-store` or `ad-hoc` sign with an Apple Distribution identity (`--export-method`), always produce an `.ipa`, and reject `udid`/`device_id`. `app-store` needs `configuration: "release"`. Both are `iphone` only. Env `XCROSS_EXPORT_METHOD` |
| `sign` | `false` | Development-sign for one device. Needs `udid` (CI has no device attached) or `device_id` |
| `udid` / `device_id` | | `-u` / `-d` |
| `target_platform` | | `iphone` or `simulator` (no signing; set `ipa: false` with `simulator` because `ipa` defaults to `true`) |
| `bundle_id_mode` | | `original`/`prefixed` → `XCROSS_BUNDLE_ID` |
| `app_group` | | → `XCROSS_APP_GROUP` (API keys cannot create App Groups) |
| `offline` | `false` | → `XCROSS_OFFLINE=1` |
| `verbose` | `false` | `xcross --verbose …` |
| `extra_args` | | Appended to the command |
| `xcross_path` | | Override the xcross binary |
| all `xcross_auth` options | | When given, authentication runs first. With `sign: true` or a distribution `export_method` and none given, the lane context API key is used |

### xcross_flutter_build

| Option | |
|---|---|
| `target`, `flavor`, `build_name`, `build_number` | Flutter entry point, flavor, version and build number |
| `dart_defines` | Array of `KEY=VALUE` or a Hash |
| `dart_define_from_file` | Array of files |
| `split_debug_info`, `obfuscate` | `obfuscate` requires `split_debug_info` |
| `tree_shake_icons`, `pub` | `false` adds `--no-tree-shake-icons` / `--no-pub` |

### xcross_compose_build

| Option | |
|---|---|
| `bundle_id`, `app_name` | Override the iOS bundle identifier and product name |
| `entry` | `auto`, `swift` or `kotlin` |
| `ios_app_dir` | iOS host app directory relative to the project root |

### xcross_swift_build

| Option | |
|---|---|
| `project` | Swift/Xcode container override (`--project`: `Package.swift`, `.xcodeproj`, or `.xcworkspace`) |
| `scheme` | Xcode scheme override (`--scheme`) |
| `product` | SwiftPM or Xcode product override (`--product`) |
| `bundle_id`, `app_name` | Override the iOS bundle identifier and product name |

### Lane context after a build

| Key | |
|---|---|
| `XCROSS_OUTPUT_PATH` | `.ipa` or `.app` (also the return value) |
| `XCROSS_IPA_PATH`, `IPA_OUTPUT_PATH` | When an `.ipa` was built, so `resign`, `firebase_app_distribution` and friends find it |
| `XCROSS_APP_PATH` | When an `.app` was built |
| `XCROSS_SIGNED_BUNDLE_ID` | Bundle id from `(signed as …)` |
| `XCROSS_EXPORT_METHOD` | `development`, `app-store` or `ad-hoc` |
| `DSYM_OUTPUT_PATH` | A `*.dSYM` next to the output, when present |

The path comes from xcross's `Wrote …` line, falling back to the newest artifact in `build/xcross-ios` (or `build/xcross-ios-simulator` / `build/xcross-ios/simulator`) written during this build; an older one left from an earlier build is never picked. Exit code 64 from xcross means an unsupported option for that xcross version.

## xcross_upload

Runs `xcross upload <ipa>`. The lane fails when xcross exits non-zero: the `.ipa` checks fail, the app record is missing, Apple rejects the build, or processing outlasts `timeout`.

| Option | Default | |
|---|---|---|
| `ipa` | `XCROSS_IPA_PATH` / `IPA_OUTPUT_PATH` | The signed `.ipa`. When it defaults to a result from an xcross build action, that build must have used `export_method: "app-store"` |
| `app_id` | | `--app-id`. Env `XCROSS_APP_STORE_APP_ID`. Without it xcross looks the app up by bundle id |
| `wait` | `true` | `false` adds `--no-wait` |
| `timeout` | `30` | `--timeout`, minutes to wait for processing (a positive integer) |
| `dry_run` | `false` | `--dry-run`: check the `.ipa` and find the app, upload nothing |
| all `xcross_auth` options | | When given, authentication runs first. Otherwise, if xcross is not signed in yet, the lane context API key is used |

Sets `XCROSS_UPLOAD_ID` in the lane context (also the return value).

## Development

```sh
cd ci/fastlane
bundle config set --local path vendor/bundle
bundle install
bundle exec rspec
```
