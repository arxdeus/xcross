---
title: Entitlements
description: Keep push, associated domains, Sign in with Apple and App Groups working, because xcross enables the matching App ID capabilities and signs with what the profile grants.
---

Your project's `.entitlements` file is the source of truth. xcross embeds it at build time, switches on the matching App ID capabilities before provisioning, and signs with exactly what the issued profile grants.

```flow
code | `.entitlements` | `CODE_SIGN_ENTITLEMENTS`
lock | Ad-hoc signature | embedded at build time
key | Capabilities | enabled on the App ID
archive | Profile | grants the values
check | Signed | profile wins over the file
```

```cards
zap | Nothing to click | Push, Associated Domains, Sign in with Apple and more are switched on for you.
shield | Profile-checked | Only granted entitlements are signed, so installd never refuses the app.
package | Survives re-signing | `--ipa` keeps entitlements for Sideloadly, AltStore, zsign, fastlane `resign`.
layers | Per extension | Each `.appex` gets its own entitlements and profile.
```

## Usage

Declare entitlements the usual way. For Flutter that is the `CODE_SIGN_ENTITLEMENTS` file of the build configuration, such as `ios/Runner/Runner.entitlements`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.developer.associated-domains</key>
  <array><string>applinks:example.com</string></array>
  <key>com.apple.developer.applesignin</key>
  <array><string>Default</string></array>
</dict>
</plist>
```

Then run as usual:

```sh tab="Flutter"
xcross flutter run
```

```sh tab="Compose"
xcross compose run
```

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross flutter run</div>

```text
Enabled the APPLE_ID_AUTH capability on com.example.app
Enabled the ASSOCIATED_DOMAINS capability on com.example.app
✓ Signing app                           5.0s
```

</div>

> [!IMPORTANT]
> Sign in with Apple, push, passkeys and associated domains are bound to the real bundle id. Use the **original** App ID, see [Bundle identity](bundle-identity.md).

## Entitlement and capability map

A profile only grants what the App ID has enabled. xcross maps each declared key to a capability type and switches it on first. Presence of the key is what matters, values are ignored: an empty `associated-domains` array still needs the capability.

| Entitlement key                                    | App ID capability         |
| -------------------------------------------------- | ------------------------- |
| `aps-environment`                                  | `PUSH_NOTIFICATIONS`      |
| `com.apple.developer.applesignin`                  | `APPLE_ID_AUTH`           |
| `com.apple.developer.associated-domains`           | `ASSOCIATED_DOMAINS`      |
| `com.apple.security.application-groups`            | `APP_GROUPS`              |
| `com.apple.developer.in-app-payments`              | `APPLE_PAY`               |
| `com.apple.developer.healthkit`                    | `HEALTHKIT`               |
| `com.apple.developer.homekit`                      | `HOMEKIT`                 |
| `com.apple.developer.icloud-container-identifiers` | `ICLOUD`                  |
| `com.apple.developer.ubiquity-kvstore-identifier`  | `ICLOUD`                  |
| `com.apple.developer.game-center`                  | `GAME_CENTER`             |
| `com.apple.developer.networking.wifi-info`         | `ACCESS_WIFI_INFORMATION` |
| `com.apple.developer.siri`                         | `SIRIKIT`                 |
| `com.apple.developer.pass-type-identifiers`        | `WALLET`                  |
| `com.apple.developer.networking.multipath`         | `MULTIPATH`               |
| `com.apple.developer.networking.networkextension`  | `NETWORK_EXTENSIONS`      |
| `com.apple.developer.nfc.readersession.formats`    | `NFC_TAG_READING`         |

Keys that are not capabilities are skipped on purpose: `application-identifier`, `com.apple.developer.team-identifier`, `get-task-allow`, `keychain-access-groups` and `beta-reports-active` come from the profile itself, and Apple rejects requests to "enable" them.

Enabling is additive and idempotent. An App ID that already has the capabilities costs one lookup.

## How it works

```flow vertical
code | Build | entitlements embedded in the ad-hoc signature
eye | Read back | from the binary (Flutter) or Info.plist (Compose)
key | Enable | missing capabilities on each App ID
archive | Issue profile | grants what is enabled
lock | Merge | profile values win, wildcards take your values
```

<details>
<summary>How Flutter and Compose hand entitlements to the signer</summary>

- **Flutter**: device builds embed the `CODE_SIGN_ENTITLEMENTS` file in the ad-hoc signature of `Runner`, and each extension's own file in its signature. At sign time xcross reads them back from the main executable, so no private key has to ship inside an unsigned `.ipa`.
- **Compose**: the assembler records declared entitlements and capability types under private `Info.plist` keys, `XCrossEntitlements` and `XCrossCapabilities`. They exist only between assembly and signing.

A plist xcross cannot parse is treated as "nothing declared" rather than failing the install. Signing still works off the profile.

</details>

<details>
<summary>Merge rules: who wins, the file or the profile</summary>

| Case                                                              | Result                                                       |
| ----------------------------------------------------------------- | ------------------------------------------------------------ |
| Profile-owned key (`application-identifier`, `get-task-allow`, …) | profile value, always                                        |
| Profile grants a wildcard (`*` or `("*")`)                        | your declared value                                          |
| Profile grants a concrete value                                   | profile value, for example `aps-environment` = `development` |
| Profile does not grant the key                                    | left out                                                     |

The wildcard rule matters for associated domains. A development profile grants `*`, and signing that verbatim leaves the app declaring a literal `*`. iOS then cannot match the host an `ASWebAuthenticationSession` waits for, and the flow dies instantly with "Login was cancelled".

</details>

## App Groups

App Groups let an app and its extensions share a container. They follow the same rule, the profile decides:

```cards
key | Apple ID | xcross registers the group, enables the capability and links it to every App ID.
lock | API key | Apple's public API cannot link a group. Attach it yourself, then set `XCROSS_APP_GROUP`.
refresh | Qualified per team | `group.com.example.Shared` becomes `group.XCR-<TEAM>.com.example.Shared`.
eye | Runtime key | `AppGroupId` in every `Info.plist` is rewritten to match.
```

```sh
# API key users: use a group already attached to the App IDs, as-is
XCROSS_APP_GROUP=group.com.example.Shared xcross flutter run
```

The full story, including every API route Apple rejects, is in [App extensions](app-extensions.md#app-groups-sharing-data-with-the-app).

## Apple developer services by backend

```matrix
 | Apple ID | App Store Connect API key
Enable capabilities | yes, warns if Apple refuses the call | yes
Create and link App Groups | yes, legacy `QH65B2` protocol | no
Use an existing App Group | yes | yes, with `XCROSS_APP_GROUP`
Host | `developerservices2.apple.com` | `api.appstoreconnect.apple.com`
```

When a backend cannot switch capabilities on, xcross warns once and builds anyway:

```text
This backend cannot switch App ID capabilities on, so any the app declares (Sign in with Apple, Associated Domains, push) will be missing from its profile. Use an App Store Connect API key for those.
```

## Limits

> [!WARNING]
> Free Apple ID accounts cannot use Push Notifications or Associated Domains. This is Apple's limitation. The app still installs, provisioned without them.

> [!NOTE]
> A development profile carries `aps-environment` = `development`, whatever your file declares.

> [!NOTE]
> Simulator builds leave entitlements out. The simulator refuses ad-hoc binaries with restricted entitlements. See [Code signing](code-signing.md#simulator-signing).

A capability the team cannot have never costs the build. xcross reports it and provisions without it:

```text
Could not enable the HEALTHKIT capability: …
  com.example.app is provisioned without it.
```

## Troubleshooting

<details>
<summary>"Login was cancelled" right after an ASWebAuthenticationSession starts</summary>

The associated domain did not land in the signature. Check that the App ID is the **original** one and that `ASSOCIATED_DOMAINS` was enabled during the run. On a free account this capability is unavailable.

</details>

<details>
<summary>Sign in with Apple sheet never appears</summary>

`ASAuthorizationController` refuses to present without the `APPLE_ID_AUTH` capability. Declare `com.apple.developer.applesignin`, use the original App ID, and rerun online so the profile is reissued.

</details>

<details>
<summary>I added an entitlement and offline runs fail</summary>

A new capability changes the profile, and that needs Apple. Run once online. See [Working offline](authentication.md#working-offline).

</details>

<details>
<summary>Check which entitlements a built binary carries</summary>

```sh
strings "build/xcross-ios/<app>.app/<Executable>" | grep -A3 associated-domains
```

</details>

## Related

```cards
shield | Code signing | The signer and profile merge. | code-signing.md
package | Bundle identity | Original App ID for bound services. | bundle-identity.md
layers | App extensions | App Groups in depth. | app-extensions.md
settings | App resources | Icons, launch screen, Info.plist. | app-resources.md
```
