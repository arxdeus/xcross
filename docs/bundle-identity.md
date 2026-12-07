---
title: Bundle identity
description: Control which bundle id and App ID xcross signs your app with, original or XCR- prefixed, and commit the choice for CI.
---

Every device build needs an App ID on your Apple team. xcross reads the bundle id from your project, then registers either that exact id or a team-qualified `XCR-` form, and remembers which.

```flow
code | Project | `Info.plist` or `project.pbxproj`
help | Choose | original or prefixed
key | Register | App ID on your team
check | Sign | `CFBundleIdentifier` rewritten
```

```cards
package | Original | `com.example.app`. Needed for Sign in with Apple, push, passkeys, associated domains.
shield | Prefixed | `XCR-TEAM.com.example.app`. Never collides with another team. The default.
settings | Saved | `bundle_id` in `pubspec.yaml` or `xcross_project.yaml`, ready to commit.
```

## Where the bundle id comes from

```sh tab="Flutter"
# 1. literal CFBundleIdentifier in ios/Runner/Info.plist (no $(…) variables)
# 2. otherwise PRODUCT_BUNDLE_IDENTIFIER of the application target
#    in ios/Runner.xcodeproj/project.pbxproj
xcross flutter run
```

```sh tab="Compose"
# read from the app target of the iOS app's *.xcodeproj for the build
# configuration (Debug, or Release with --configuration release)
xcross compose run
# or override it:
xcross compose build --bundle-id com.example.app
```

For Flutter, the same sources Flutter's own tooling uses on non-macOS hosts. Step 2 reads the **application** target specifically: a project with app extensions declares several `PRODUCT_BUNDLE_IDENTIFIER`s, and the extension's often comes first in the file.

For Compose, build settings are layered as Xcode does (project xcconfig, project settings, target xcconfig, target settings) with `$(inherited)`, `$(VAR)` and `${VAR}` expanded. A setting that expands to nothing, such as `${BUNDLE_ID}${TEAM_ID}` from an uncommitted xcconfig, falls back to the default with a warning to pass `--bundle-id`. See [Compose](compose.md).

The packed `.app`'s `Info.plist` is derived from `ios/Runner/Info.plist` when present. `$(MARKETING_VERSION)` and `$(CURRENT_PROJECT_VERSION)` expand from the application target's build settings, and embedded extensions inherit those versions, as iOS requires.

## Original vs prefixed

```matrix
 | Prefixed | Original
Example | `XCR-ABCDE12345.com.example.app` | `com.example.app`
Collides with another team | never | if they own it, xcross falls back to prefixed
Sign in with Apple, push | no | yes
Passkeys, associated domains | no | yes
Default | yes | no
```

The prefixed id is `XCR-<first segment of the account id>.<bundle id>`, where the account id is your Apple team id or App Store Connect issuer UUID, uppercased. An id that already starts with `XCR-<segment>.` is stripped first, so it is never prefixed twice.

> [!IMPORTANT]
> Sign in with Apple puts the bundle id in the identity token's `aud`. Passkeys and `ASWebAuthenticationSession` HTTPS callbacks are bound through the App ID's AASA `webcredentials` entry. Push and associated domains are provisioned per App ID. All of these break under a prefixed id, so pick **original** if your app uses any of them.

## App ID on device

On an app's first device build for your team, `xcross flutter run` and `xcross compose run` ask:

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross flutter run</div>

```text
First build of com.example.app on this team. Which App ID should xcross register? The answer is saved to pubspec.yaml.
  [1] XCR-ABCDE12345.com.example.app  (prefixed, never collides with another team)
  [2] com.example.app  (original, needed for Sign in with Apple, push, passkeys and associated domains)
Choose 1 or 2 [1]: 2
› Saved        bundle_id: original pubspec.yaml
```

</div>

`1`, `prefixed` or Enter pick prefixed. `2` or `original` pick original. Whatever was actually registered is saved: if another team owns the original id, xcross warns and saves `prefixed` so it doesn't retry the same failure on every build.

```text
Could not register com.example.app (…); it is likely owned by another team. Using the prefixed App ID instead.
```

### Order of precedence

```flow vertical
zap | `XCROSS_BUNDLE_ID` | `original` or `prefixed`, one run only
settings | Saved `bundle_id` | from `xcross_project.yaml` or `pubspec.yaml`
key | Existing App ID | original first, then prefixed, already on the team
help | Ask | interactive terminal only
shield | Fallback | prefixed, nothing saved
```

CI and IDE debug sessions cannot be asked (a DAP session speaks its protocol over stdin), so they use the saved `bundle_id`. Commit it after the first local run. Only when nothing is saved and the team has no App ID yet do they register the prefixed id, with a warning:

```text
Registering the prefixed App ID XCR-ABCDE12345.com.example.app without asking; set XCROSS_BUNDLE_ID=original to register com.example.app instead.
```

## Configuration

```yaml tab="pubspec.yaml"
xcross:
  bundle_id: original # or prefixed
```

```yaml tab="xcross_project.yaml"
bundle_id: original # or prefixed
```

Settings are read from `xcross_project.yaml` when it exists, even in a Flutter project, otherwise from the `xcross:` section of `pubspec.yaml`. A project with neither (a Compose app) gets a new `xcross_project.yaml`. Edits keep the rest of the file, comments included.

| Key / variable     | Values                 |                                                                |
| ------------------ | ---------------------- | -------------------------------------------------------------- |
| `bundle_id`        | `original`, `prefixed` | saved choice, commit it                                        |
| `XCROSS_BUNDLE_ID` | `original`, `prefixed` | overrides for one run                                          |
| `--bundle-id`      | any id                 | `compose build` / `compose run`: override `CFBundleIdentifier` |

Anything else fails fast: `XCROSS_BUNDLE_ID must be "original" or "prefixed", not "…".`

## What gets rewritten

When the signed id differs from the project's, xcross logs `App ID  com.example.app → XCR-….com.example.app` and rewrites the built bundle, never your sources:

- `CFBundleIdentifier` of the app.
- Each extension's id, keeping it nested: `com.example.app.Share-Extension` becomes `XCR-….com.example.app.Share-Extension`.
- `CFBundleURLSchemes` entries derived from the bundle id (such as `ShareMedia-<bundle id>`), so an extension's hand-off URL still reaches the app.
- App Groups and `AppGroupId`, see [Entitlements](entitlements.md).

Before install xcross verifies the signed `Info.plist` carries the exact id it provisioned, and launches that exact id.

> [!NOTE]
> xcross only treats `XCR-<identity>.<bundle id>` as its own build. A production build of the same app installed under the bare id is signed without `get-task-allow`, and debugging it would fail with "Permission to debug … was denied".

## Troubleshooting

<details>
<summary>Sign in with Apple says the token audience is wrong</summary>

The app is running under a prefixed id. Switch to the original id for one run, then save it:

```sh
XCROSS_BUNDLE_ID=original xcross flutter run
```

Or set `bundle_id: original` in `pubspec.yaml` / `xcross_project.yaml`.

</details>

<details>
<summary>I keep getting asked which App ID to use</summary>

The answer could not be saved, and xcross said `Could not save bundle_id to … (…); you will be asked again next time.` Make the file writable, or add `bundle_id` by hand.

</details>

<details>
<summary>The app shows up twice on the phone</summary>

The prefixed and original ids are different apps to iOS. Delete the one you no longer use. Changing `bundle_id` registers a new App ID, which counts against the free-account limit of 10 per 7 days.

</details>

## Related

```cards
shield | Code signing | Certificates, profiles, signer. | code-signing.md
lock | Entitlements | Capabilities bound to the App ID. | entitlements.md
layers | App extensions | Nested extension ids. | app-extensions.md
key | Authentication | Which team signs. | authentication.md
```
