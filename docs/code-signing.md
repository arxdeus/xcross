---
title: Code signing
description: How xcross provisions certificates and profiles and signs Mach-O binaries in-process, so iOS installs your app without codesign or a Mac.
---

xcross signs in-process. No `codesign`, no `ldid`, no `zsign`. It provisions a development certificate and profile against your Apple account, then writes the Mach-O code signature itself in pure Dart, on Windows, Linux and macOS alike.

```flow
key | Session | from `xcross auth`
shield | Certificate | reused or issued
smartphone | Device + App ID | found or registered
archive | Profile | `IOS_APP_DEVELOPMENT`
lock | Sign | Mach-O + CodeResources
play | Install | verified bundle id
```

```cards
zap | Automatic | `xcross flutter run` and `xcross compose run` provision and sign on every device run.
archive | Cached | Certificate, key and profiles are reused, and cover offline runs.
shield | Careful with your team | Only profiles xcross created are ever deleted.
code | Byte-level signer | SHA-256 code directory, entitlements, requirements and CMS, written in Dart.
```

## Usage

Sign in once (see [Authentication](authentication.md)), then any device run signs for you:

```sh tab="Flutter"
xcross flutter run
```

```sh tab="Compose"
xcross compose run
```

To produce a signed bundle without launching it, add `--sign` to a build. It signs with the account saved by `xcross auth` and a development profile for one device: `--udid`, else `--device-id`, else the connected device.

```sh tab="Flutter"
xcross flutter build --sign
xcross flutter build --sign --udid 00008110-000A1B2C3D4E5F60
```

```sh tab="Compose"
xcross compose build --sign
```

Signing does not depend on the build mode. A debug (JIT) build, a profile build and a release (AOT) build for a device are all signed the same way, from any host, and `--sign` combines with `--ipa`, so `xcross flutter build --release --ipa --sign` writes a signed release `.ipa`. Only simulator builds differ: they are ad-hoc signed and debug-only, see [Simulator signing](#simulator-signing) and [Build modes](flutter-build.md#build-modes-and-targets).

> [!NOTE]
> `--sign` uses a **development** profile (`IOS_APP_DEVELOPMENT`), for registered devices. For TestFlight or the App Store, use a release build with `--export-method app-store`; for direct distribution to registered devices use `--export-method ad-hoc`. These use a separate Apple Distribution identity and require an App Store Connect API key. See [Distribution](distribution.md).

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross flutter run</div>

```text
✓ Compiling Runner                      0.6s
›  App ID       com.example.app → XCR-TEAMID.com.example.app
›  Extension    XCR-TEAMID.com.example.app.Share-Extension
✓ Signing app                           5.0s
✓ Installing to device                  9.8s
```

</div>

## How provisioning works

The flow mirrors xtool's certificate and profile operations, step for step.

```steps
Certificate | | Reuse the cached identity when its serial is still on the team and unexpired. Otherwise issue a new `DEVELOPMENT` certificate from a fresh CSR.
App ID and device | | Find or register the bundle id and the device UDID. Devices are looked up first, since Apple limits registrations per membership year.
Capabilities | | Switch on the App ID capabilities the app's entitlements need. See [Entitlements](entitlements.md).
Profile slot | | Free a development profile slot, but only of a profile xcross made.
Profile | | Resolve the certificate's team-side id by serial, attach every iOS device on the team, create an `IOS_APP_DEVELOPMENT` profile.
```

<details>
<summary>Certificates: reuse, quota and revocation</summary>

- The certificate and its private key live in `cert.pem` and `key.pem`, with `state.json` recording the serial and expiry. A cached identity is reused as long as its serial is still on the team and it has not expired.
- If the cached serial is gone from the team, xcross logs `Cached Development certificate serial … is gone from the team; revoking leftovers and re-issuing.`
- When Apple answers a new certificate with `409` (quota), every certificate on the team is revoked first, the same as xtool's free-team behaviour. Each revocation is announced: `Revoking certificate <id>: its private key is not on this machine. Apps still signed with it must be re-signed.`
- The serial is matched against the team's certificate list locally, because Apple returns an empty page for `filter[serialNumber]`.
- Certificates and profiles minted up to an hour ahead of the local clock are accepted.

</details>

<details>
<summary>Profiles: naming and the one-slot rule</summary>

Every profile xcross creates is named `xcross Development <microseconds>`. That prefix is how it tells its own profiles from one a release pipeline made for the same App ID.

Before issuing a profile, xcross frees a slot only by deleting a profile it created, or a lone development profile occupying the App ID's only slot:

```text
Replacing the development profile "…" - it occupies the only profile slot for this App ID.
Leaving the existing profile "…" alone - xcross did not create it and it is not a development profile.
```

Release profiles are never deleted.

</details>

<details>
<summary>Devices: every iOS device on the team</summary>

The profile lists every iPhone, iPad and iPod registered on the team, not only the one you are running on, because Apple's profile creation is picky about device membership. An empty team fails with `No iOS devices are registered on this team. Plug in a device and retry.`

</details>

## Where signing material lives

Everything sits under the xcross config directory, one subtree per account (Apple team id or App Store Connect issuer):

```text
<config-dir>/signing/
  <account>/
    identity/
      cert.pem          development certificate
      key.pem           its RSA private key, owner-only
      state.json        serial, certificate id, expiry
    profiles/
      <bundle-id>/
        profile.mobileprovision
```

This cache is what [offline signing](authentication.md#working-offline) reads. `xcross auth clean` deletes the whole `signing/` tree.

## How the signer works

```flow vertical
package | Inspect | preflight the whole bundle without changing it
refresh | Clean | remove stale signatures, embed profiles
layers | Nested first | frameworks, dylibs, then each `.appex`
archive | Seal resources | `_CodeSignature/CodeResources`
lock | Sign the app | main executable, last
```

`BundleSigner` signs inside out: nested frameworks and loose dylibs first, then each extension with **its own** profile and entitlements, then the app. Each bundle gets `embedded.mobileprovision` and a `CodeResources` seal. Files are written through a temporary sibling and an atomic rename.

Before install, xcross checks that the signed `Info.plist` carries the exact bundle id it provisioned, closing the only gap between the planned and the installed identity.

<details>
<summary>Inside the Mach-O code signature</summary>

The signer handles xcross-generated thin arm64 Mach-O files. It injects `LC_CODE_SIGNATURE` into the load-command slack when missing, grows `__LINKEDIT` to cover the signature and writes a `CS_SuperBlob` with:

| Slot           | Content                                                                                                                                                                      |
| -------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Code directory | version `0x20400`, SHA-256 per 4 KiB page, exec-segment fields, `CS_EXECSEG_MAIN_BINARY` on executables, `CS_EXECSEG_ALLOW_UNSIGNED` when `get-task-allow` is set            |
| Special slots  | `Info.plist` (-1), requirements (-2), resources (-3), entitlements (-5), DER entitlements (-7)                                                                               |
| Requirements   | designated requirement: `identifier "<id>" and anchor apple generic and certificate leaf[subject.CN] = "<subject>" and certificate 1[field.1.2.840.113635.100.6.2.1] exists` |
| Entitlements   | XML and DER forms                                                                                                                                                            |
| CMS            | detached SignedData over the code directory, carrying the legacy 20-byte cdhash plist and full 32-byte `CDHashes2`                                                           |

`CS_` blobs are big-endian inside the little-endian Mach-O.

</details>

<details>
<summary>Which entitlements end up in the signature</summary>

The issued profile is the authority, because installd checks the signature against it.

- Keys the profile owns are never moved by the app: `application-identifier`, `com.apple.developer.team-identifier`, `get-task-allow`, `beta-reports-active`, `keychain-access-groups`.
- Where the profile grants a **wildcard** (`*`, or `("*")` for Sign in with Apple), the app's declared value replaces it. Otherwise the app would declare a literal `*` and associated-domain callbacks would fail.
- Where the profile names a concrete value, it wins. A project declaring `aps-environment` `production` against a development profile is signed with `development`.
- A key the profile does not grant is left out: installd would refuse it anyway.

See [Entitlements](entitlements.md) for how those grants get onto the profile.

</details>

## Ad-hoc signing at build time

Device builds without `--sign` still get an **ad-hoc** signature (`codesign -s -` equivalent): a code directory flagged `CS_ADHOC`, no team, an empty requirement set and an empty CMS wrapper, but real entitlement blobs. It needs no certificate, so it runs on any host.

That is how `xcross flutter build --ipa` (debug, profile or release) keeps the project's `CODE_SIGN_ENTITLEMENTS` for re-signers that preserve binary entitlements (Sideloadly, AltStore, zsign, fastlane `resign`). At device run time xcross reads the same entitlements back out of the ad-hoc signature, so no private key ships inside an unsigned `.ipa`.

## Simulator signing

```matrix
 | Device | Simulator
Build modes | all (Flutter: debug, profile, release) | Flutter: debug only
Who signs | in-process signer | ad-hoc (Flutter: in-process, Compose: `/usr/bin/codesign --force --sign - --timestamp=none`)
Host | any | Flutter: any, Compose: macOS only
Profile | development profile | none, ad-hoc
Entitlements | from the profile | left out
```

Simulator builds need no account or profile: they are always ad-hoc signed. Flutter simulator builds are signed in-process like device builds, on any host. Compose simulator builds run on macOS and sign with the system `codesign`: every framework and loose `Frameworks/*.dylib` (including Swift back-deployment libraries), then the app. Restricted entitlements are left out in both cases because the simulator refuses ad-hoc binaries that carry them.

Flutter simulator builds are debug-only because Flutter's simulator engine is JIT in every mode, the same limit `flutter build ios --simulator` has on a Mac. Profile and release AOT builds target devices. See [Build modes](flutter-build.md#build-modes-and-targets).

## Free vs paid teams

```matrix
 | Free Apple ID | Paid team
Sign and install on your device | yes | yes
Profile lifetime | 7 days | per Apple's paid terms
App IDs | 10 per 7 days | per Apple's paid terms
Push, Associated Domains | no (Apple limitation) | yes
App Store Connect API key | no | yes
App Groups | yes, with Apple ID login | Apple ID login, or attach manually for API keys
```

> [!WARNING]
> Each app extension consumes its own App ID. On a free account, an app with two extensions uses three of the ten weekly App IDs. Run out and provisioning fails with `Could not provision the app extension …`.

> [!NOTE]
> A free account's profile expires after 7 days. Run once online before that and xcross issues a fresh one. Offline runs keep working only while the cached profile is valid.

## Troubleshooting

<details>
<summary>The cached profile for "…" does not include device …</summary>

You are offline with a new device. Adding a device to a profile needs Apple: reconnect and run once with this device attached. Later runs work offline.

</details>

<details>
<summary>No cached signing profile for "…" to sign with offline</summary>

This app never ran online for this account. Run once while connected so xcross can provision it.

</details>

<details>
<summary>Install fails with 0xe8008015</summary>

`A valid provisioning profile for this executable was not found.` The signature carries something the profile does not grant, usually an App Group. xcross normally prevents this by reading the grant from the profile. Rerun online to reissue profiles, and see [App extensions](app-extensions.md#the-profile-decides-not-the-request).

</details>

<details>
<summary>The in-process signer currently supports xcross-generated .app directories only</summary>

Signing takes an existing `.app` directory, not an `.ipa`. Point the command at the unpacked `.app` xcross built.

</details>

<details>
<summary>Start over with a clean slate</summary>

```sh
xcross auth clean
xcross auth --apple-id you@example.com
```

The next run issues a new certificate and fresh profiles.

</details>

## Related

```cards
key | Authentication | Apple ID or API key, and offline signing. | authentication.md
package | Bundle identity | Which App ID gets registered. | bundle-identity.md
lock | Entitlements | Capabilities and App Groups. | entitlements.md
layers | App extensions | Per-extension App IDs and profiles. | app-extensions.md
```
