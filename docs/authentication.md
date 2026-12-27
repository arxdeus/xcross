---
title: Authentication
description: Sign in once with an Apple ID or an App Store Connect API key so xcross can provision and sign apps for your device.
---

xcross signs and provisions in-process, for Flutter and Compose alike. It talks to Apple's Developer Services directly, so you sign in once with `xcross auth` and every later build reuses that session.

```sh tab="Apple ID"
xcross auth --apple-id you@example.com
# prompts for password + 2FA code
```

```sh tab="API key"
xcross auth --issuer-id <uuid> --key-id <id> --private-key ./AuthKey_ABC123.p8
```

```cards
key | Apple ID | Free account works. Password and 2FA once, then only a sealed session token is kept.
lock | API key | Paid team, no prompts. Made for CI.
shield | Signs offline | After one online run, an app keeps signing from the cache.
refresh | One command to reset | `xcross auth clean` removes every credential and minted certificate.
```

## Which one?

```matrix
 | Apple ID | API key
Apple account needed | free account works | paid Developer Program
Interactive login | password + 2FA once | none, good for CI
Protocol | the one Xcode speaks, undocumented | official and documented
Build, sign, install, run | yes | yes
App Groups managed for you | yes | no, attach one yourself
Stored on disk | encrypted session token | IDs + path to the `.p8`
```

App Groups are the only functional difference, and it is Apple's doing. The public App Store Connect API has no App Groups resource at all, while the older protocol Xcode uses does. It only matters for apps whose share or action extension hands data back to the app. See [App extensions](app-extensions.md#app-groups-sharing-data-with-the-app).

> [!WARNING]
> Use a **separate** Apple ID, not your main one. xcross signs in through a non-standard path for non-macOS hosts, and Apple may treat that as unusual activity. An account used with xcross can end up locked, and an appeal may not reinstate it. A throwaway free account is all you need.

## Apple ID sign-in

```steps
Run auth | xcross auth --apple-id you@example.com | Omit `--apple-id` and xcross prompts for it.
Read the heads-up | | It names the Omnisette server your anisette comes from.
Enter the password | | Typed hidden. `--password` exists for scripts, but avoid it in shell history.
Enter the 2FA code | | Sent via SMS or to a trusted device. The prompt says which.
Pick a team | | Only asked when the account has several active teams.
```

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross auth --apple-id you@example.com</div>

```text
Heads up:
  Anisette data comes from the remote Omnisette server at
  https://mac-ani.jkcoxson.com — a third party you must trust with your
  device identity (self-host an omnisette-server to avoid
  this). Your credentials are only ever sent to Apple.
  Consider using a secondary Apple ID since this is a
  private API.
Password:
✓ Resolving GrandSlam endpoints
Enter the verification code sent to your trusted device: 123456
✓ Signing in with Apple ID
✓ Fetching Developer Services session
✓ Fetching Developer Services teams
✓ Signed in as you@example.com. Session saved to …/grandslam-session.json
```

</div>

```flow
key | GrandSlam login | SRP password proof + 2FA
shield | Anisette | Mac identity from Omnisette
refresh | Token exchange | `com.apple.gs.xcode.auth`
check | Team chosen | session saved, sealed
```

Your password is never stored. What lands on disk is the Developer Services session, the chosen team id and the Omnisette URL, in `grandslam-session.json`.

<details>
<summary>How the session file is protected</summary>

The session is sealed with AES-256-GCM before it is written, as an owner-only file. The key is not baked into the binary. It is derived per install with HKDF-SHA256 from a random 32-byte key file (`local.key`, mode 600, created on first use) and the machine id (`/etc/machine-id` on Linux, `IOPlatformUUID` on macOS).

So a session copied to another machine, or one whose key file is gone, cannot be opened. xcross reports it as unreadable and asks you to sign in again. A session saved by an older release in plaintext is read once and immediately rewritten sealed, with no re-login.

</details>

## App Store Connect API key

```steps
Create a key | | App Store Connect › Users and Access › Integrations. Download `AuthKey_<keyId>.p8`.
Save it | xcross auth --issuer-id <uuid> --key-id <id> --private-key ./AuthKey_ABC123.p8 | All three flags, or none.
Build | xcross flutter run | No prompts from here on.
```

- `--issuer-id` is the "Issuer ID" (one per team). `--key-id` is the "Key ID" shown next to the key.
- Only the IDs and the **absolute path** of the `.p8` go into `appstoreconnect.json`. The key itself is never copied.
- Requests carry a short-lived ES256 JWT (audience `appstoreconnect-v1`, 15 minutes, under Apple's 20-minute cap).
- `--anisette-url` with key flags is an error: anisette only applies to Apple ID login.

Saving a key clears any Apple ID session, so a stale session can never shadow the key you just chose.

> [!TIP]
> On CI, attach the App Group to your App IDs once by hand and export `XCROSS_APP_GROUP=group.com.example.Shared`. See [App extensions](app-extensions.md#app-store-connect-api-keys).

## How the session is chosen

```flow vertical
key | Apple ID session | used when present and valid
lock | API key | used otherwise
alert | Neither works | error lists both `xcross auth` forms
```

At build time xcross loads the Apple ID session first. A session that cannot be read on this machine falls through to the API key. If neither works, the run stops with:

```text
No usable Apple ID session or App Store Connect credentials found. Run either:
    xcross auth --apple-id <email>
or:
    xcross auth --issuer-id <id> --key-id <id> --private-key <path-to-AuthKey_XXXX.p8>
```

## Working offline

Apple is only needed to provision: the first run of an app on a device, or when something about it changes. After that, `xcross flutter run` and `xcross compose run` keep working without a network.

```flow
key | First run | online: App ID, certificate, profile
archive | Cached | certificate + profile saved for that app
zap | Later runs | Apple unreachable or session expired: sign from the cache
```

```sh
XCROSS_OFFLINE=1 xcross flutter run   # skip Apple entirely, even when online
```

Offline signing still needs, for that app and device:

- one earlier online run, so a profile is cached
- a profile that lists the device and hasn't expired (7 days on free accounts)
- no new extension, capability or App Group since then

When it signs offline, xcross warns `Signing offline with the cached profile: <reason>.` and installs as usual. If something is missing it says which and asks you to reconnect once. A dead network can't stall the run: the Apple ID access check gives up after 20 seconds.

Only "could not talk to Apple" falls back to the cache: socket, TLS, HTTP client errors, timeouts and Apple 5xx answers. A 401 or a revoked certificate is reported as is, never papered over. See [Code signing](code-signing.md) for what the cache holds.

## App ID

On an app's first device build, xcross asks whether to register the original bundle id or an `XCR-` prefixed one and saves it as `bundle_id` in `pubspec.yaml` (or `xcross_project.yaml`). Pick **original** for Sign in with Apple, push, passkeys and associated domains. The full rules are in [Bundle identity](bundle-identity.md).

## Remote Anisette

Apple's GrandSlam login expects **Mac**-matching machine attestation (anisette). Since Apple started rejecting Android-identifying clients (`-80046`), `xcross auth` uses a remote [Omnisette](https://github.com/SideStore/omnisette-server) **v3** server that synthesizes Mac anisette. The default is `https://mac-ani.jkcoxson.com`.

```flow
key | Apple GSA | wants Mac anisette identity
shield | Omnisette | synthesizes matching headers
settings | xcross auth | default server, or `--anisette-url`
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

`--anisette-url` wins over `XCROSS_ANISETTE_URL`. The value must be an `http` or `https` URL with a host. The chosen URL is stored with the session so later signing hits the same backend. Set `XCROSS_ANISETTE_URL` at build time to redirect a saved session to another server.

<details>
<summary>What xcross exchanges with the Omnisette server</summary>

- `GET /v3/client_info` returns the Mac client info and matching user agent.
- `WS /v3/provisioning_session` runs the one-time device provisioning handshake while xcross drives Apple's provisioning calls over HTTP.
- `POST /v3/get_headers` turns the persisted provisioning state into fresh `X-Apple-I-MD` / `X-Apple-I-MD-M` headers for each Apple request.

The provisioning state lives in `anisette-state.json`. Switching backend resets it, since provisioning material never transfers between servers.

Apple refuses device identities provisioned by xcross 2.4.1 and older with `GrandSlam error -29004` before it checks the password. `xcross auth` then replaces the saved identity, trying up to six new ones, and saves the one that signs in.

</details>

> [!IMPORTANT]
> A public Omnisette server is a **third party**. The operator sees your IP and login and signing traffic, and holds the device identity your account is attested against. Your Apple ID password and 2FA code are still sent only to Apple. Prefer a self-hosted [omnisette-server](https://github.com/SideStore/omnisette-server) and a secondary Apple ID.

### Public servers

Any omnisette-server v3 deployment, self-hosted or public, works with `--anisette-url` as an alternative to the default. If login fails because the server is unreachable, xcross says so and points you back here:

```text
Apple ID login failed: …
That Omnisette server looks unreachable. Try another from https://xcross.sh/docs/authentication/#remote-anisette with --anisette-url (or XCROSS_ANISETTE_URL).
```

## ADI libraries

Remove `--adi-library-dir` from older `xcross auth` commands. Apple ID sign-in uses [remote anisette](#remote-anisette) instead of local Android ADI libraries.

A session saved with local ADI stops working with:

```text
Saved Apple ID session uses local Android ADI anisette, which is no longer supported. Run xcross auth --apple-id <email> again.
```

Sign in again to fix it. `xcross auth clean` deletes the leftover `adi` directory with the downloaded `libCoreADI.so` and `libstoreservicescore.so`.

## Sign out

```sh
xcross auth clean
```

It deletes only authentication and signing material under the xcross config directory, leaving unrelated state such as the update-check cache:

| Removed                  | What it is                                               |
| ------------------------ | -------------------------------------------------------- |
| `appstoreconnect.json`   | saved API key IDs and `.p8` path                         |
| `grandslam-session.json` | sealed Apple ID session                                  |
| `anisette-state.json`    | Omnisette provisioning state                             |
| `local.key`              | key file that seals the session                          |
| `adi/`                   | leftover ADI libraries from older releases               |
| `signing/`               | every certificate, private key and profile xcross minted |

`xcross auth clean` takes no options. `xcross auth clear` was renamed and now fails with a pointer to `clean`.

## Flags

| Flag                   |                                                                  |
| ---------------------- | ---------------------------------------------------------------- |
| `--apple-id <email>`   | Apple ID login. Prompted if omitted.                             |
| `--password`           | Apple ID password. Prompted (hidden) if omitted.                 |
| `--anisette-url <url>` | Omnisette server for Apple ID login. Env: `XCROSS_ANISETTE_URL`. |
| `--issuer-id`          | App Store Connect Issuer ID.                                     |
| `--key-id`             | App Store Connect Key ID.                                        |
| `--private-key`        | Path to `AuthKey_<keyId>.p8`.                                    |

Key flags and `--apple-id` are mutually exclusive.

## Troubleshooting

<details>
<summary>Developer Services session has expired. Run xcross auth again.</summary>

Run `xcross auth --apple-id you@example.com` again. Until then, apps that already ran online keep signing from the cache, with a warning.

</details>

<details>
<summary>No active Developer Services teams are available</summary>

Apple returned no team with status `active` for this account. Check the account at developer.apple.com, then sign in again. When several teams are active, xcross lists them as `[1] Name (TEAMID)` and asks for a number. With stdin closed it fails with `No team selection made (stdin closed).`

</details>

<details>
<summary>The saved session cannot be read on this machine</summary>

The session was sealed on another machine, or `local.key` was deleted. Sign in again to replace it. If an API key is saved, xcross uses it meanwhile.

</details>

## Related

```cards
shield | Code signing | Certificates, profiles and the in-process signer. | code-signing.md
package | Bundle identity | Original vs `XCR-` prefixed App IDs. | bundle-identity.md
lock | Entitlements | Capabilities xcross enables for you. | entitlements.md
layers | App extensions | Share extensions and App Groups. | app-extensions.md
```
