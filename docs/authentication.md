---
title: Authentication
description: Sign in with an Apple ID or an App Store Connect API key so xcross can sign apps for your device.
---

xcross signs and provisions in-process, for Flutter and Compose alike. Pick one method.

```sh tab="Apple ID"
xcross auth --apple-id you@example.com
# prompts for password + 2FA code
```

```sh tab="API key"
xcross auth --issuer-id <uuid> --key-id <id> --private-key ./AuthKey_ABC123.p8
```

## Which one?

```matrix
 | Apple ID | API key
Free account works | yes | no
No prompts (CI) | no | yes
App Groups managed for you | yes | no
Stored on disk | session token only | IDs + `.p8` path
```

> [!IMPORTANT]
> Use a **separate** Apple ID, not your main one. xcross signs in via a non-standard path, and a throwaway free account costs nothing.

## How the session is chosen

```flow
apple | Apple ID session | wins when valid
key | API key | used otherwise
```

Saving an API key clears any Apple ID session. `xcross auth clean` removes everything: the key, the Apple ID session and every certificate, private key and profile xcross minted. The downloaded ADI libraries stay. (`auth clear` was renamed in 2.0.)

## Working offline

Apple is only needed to provision: the first run of an app on a device, or when something about it changes. After that, `flutter run` and `compose run` keep working without a network.

```flow
apple | First run | online: App ID, certificate, profile
archive | Cached | certificate + profile saved for that app
cloudOff | Later runs | Apple unreachable or session expired: sign from the cache
```

```sh
XCROSS_OFFLINE=1 xcross flutter run   # skip Apple entirely, even when online
```

Offline signing still needs, for that app and device:

- one earlier online run, so a profile is cached
- a profile that lists the device and hasn't expired (7 days on free accounts)
- no new extension, capability or App Group since then

If one is missing, xcross says which and asks you to reconnect once. A dead network can't stall the run: the Apple ID access check gives up after 20 seconds.

## App ID

On an app's first device build, xcross asks whether to register the original bundle id or an `XCR-` prefixed one and saves it as `bundle_id` in `pubspec.yaml` (or `xcross_project.yaml`). Pick **original** for Sign in with Apple, push, passkeys and associated domains. See [CLI reference](cli.md#app-id-on-first-device-run).

## Remote Anisette

Apple’s GrandSlam login expects **Mac**-matching machine attestation (anisette). By default `xcross auth` uses a remote [Omnisette](https://github.com/SideStore/omnisette-server) **v3** server (`https://mac-ani.jkcoxson.com`) that synthesizes those headers.

```flow
apple | Apple GSA | wants Mac anisette identity
shield | Omnisette | synthesizes matching headers
key | xcross auth | default server, or `--anisette-url`
check | Signed in | session saved for provisioning
```

```sh tab="Default"
xcross auth --apple-id you@example.com
# uses https://mac-ani.jkcoxson.com
```

```sh tab="Override"
xcross auth --apple-id you@example.com \
  --anisette-url https://example.test
# or: XCROSS_ANISETTE_URL=https://example.test
```

Self-host [omnisette-server](https://github.com/SideStore/omnisette-server) if you don’t want a public relay. The chosen URL is stored with the session so later signing hits the same backend (override with `XCROSS_ANISETTE_URL`).

> [!IMPORTANT]
> A public Omnisette server is a **third party** you trust with device identity material. Your Apple ID password and 2FA code are still sent only to Apple. Prefer a secondary Apple ID, or run your own server.

### Public servers

Mac Omnisette servers from [SideStore’s public directory](https://servers.sidestore.io/servers.json) — these work with `--anisette-url` (and as alternatives to the default).

## ADI libraries

`--adi-library-dir` is a **legacy** opt-in to local Android ADI libraries (`libCoreADI.so`, `libstoreservicescore.so`). Apple currently rejects that identity (`-80046`); prefer the Omnisette default above. On Windows / Linux (x64 or ARM64) the matching slice still downloads automatically when you force this path.

> [!NOTE]
> Your password is never stored.
