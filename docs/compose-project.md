---
title: Compose project detection
description: How xcross finds the KMP framework module, the app entry point and the iOS app folder, and how to steer it with flags and xcross_project.yaml.
label: Project detection
---

`xcross compose` reads your Gradle and Xcode files directly. There is no project file to write. Run it from the directory that holds `settings.gradle.kts`, and it works out what to build.

```flow
settings | settings.gradle.kts | included modules
kotlin | KMP module | `iosArm64()` + `binaries.framework`
layers | iOS app folder | `iosApp/`, nested or configured
code | Entry point | SwiftUI `@main` or Kotlin `ComposeUIViewController`
key | Identity | bundle id, name, versions
```

## What xcross looks for

```cards
archive | Gradle settings | `settings.gradle.kts` or `settings.gradle` in the current directory lists the modules.
kotlin | Framework module | A module whose build file declares the iOS target and a `binaries.framework` block.
smartphone | iOS app folder | The Xcode project, SwiftUI host, `Info.plist`, entitlements and asset catalogs.
key | App identity | Read from the app target of the `*.xcodeproj`, as Xcode does.
```

Check the result before a long build:

```sh
xcross compose doctor
```

The `Project` row shows the chosen module, and the `iOS app` row shows the iOS app folder relative to the project root.

## The framework module

Every module included from `settings.gradle.kts` (or `settings.gradle`) is a candidate. A module counts when its `build.gradle.kts` (or `build.gradle`) declares:

- the Gradle iOS target: `iosArm64()` for devices, `iosSimulatorArm64()` with `--target-platform simulator`
- a `binaries.framework` block

Comments are stripped before matching. The framework's `baseName` comes from that block, and defaults to the module name with a capital first letter. `isStatic = true` builds a static framework.

```kotlin
kotlin {
    listOf(iosArm64(), iosSimulatorArm64()).forEach {
        it.binaries.framework {
            baseName = "ComposeApp"
            isStatic = true
        }
    }
}
```

### Several framework modules

With more than one candidate, xcross picks the one the SwiftUI host imports. The match is exact: `import SharedUI` selects `SharedUI`, never `Shared`.

> [!IMPORTANT]
> Without a host import that decides, the build stops with `Found multiple KMP iOS framework modules: ... Add an iosApp Swift import to disambiguate.`

## Choosing the entry point

`--entry` on `compose build` and `compose run` decides what the `.app` launches.

```matrix
`--entry` | Builds | When the entry is missing
`auto` (default) | SwiftUI `@main` host if present, else the Kotlin entry, else only the framework | falls through
`swift` | The SwiftUI `@main` host, compiled with `swiftc` plus its Swift packages | fails
`kotlin` | A generated Objective-C runner around the Kotlin entry, ignoring any Swift host | fails
```

```sh tab="auto"
xcross compose build                   # SwiftUI host if present
```

```sh tab="kotlin"
xcross compose build --entry kotlin    # generated runner around the Kotlin entry
```

```sh tab="swift"
xcross compose run -d <device> --entry swift
```

`--framework` takes precedence over `--entry`. It builds only the Kotlin/Native framework, so another host (such as a SwiftPM package built with xtool) can link it.

### Kotlin entry

xcross scans `src/iosMain` of the framework module for a top-level function whose name starts with a capital letter and that returns a `UIViewController` or is `= ComposeUIViewController`:

```kotlin
// src/iosMain/kotlin/MainViewController.kt
fun MainViewController() = ComposeUIViewController { App() }
```

The generated runner calls it through the file's class (`MainViewControllerKt`). It links the Swift runtime from the Darwin SDK, so a framework with Swift dependencies still links without a host. It does not run any host Swift code.

### SwiftUI entry

A SwiftUI host is a type marked `@main` that conforms to `App` (or `SwiftUI.App`). Comments and string literals are ignored, and UIKit `@UIApplicationMain` delegates do not count. The host wins in `auto` mode so its `init()`, `@UIApplicationDelegateAdaptor` and SDK setup still run. See [SwiftUI host](compose-swiftui.md) for which Swift files are compiled.

## The iOS app folder

The iOS app folder holds the SwiftUI host, the Xcode project whose Swift packages are built, `Info.plist`, `Configuration/Config.xcconfig`, entitlements and `Assets.xcassets`. xcross uses, in order:

```steps
`--ios-app-dir <path>` | xcross compose build --ios-app-dir mobile/ios | On `compose build` and `compose run`.
`ios_app_dir` in the project settings | | `xcross_project.yaml`, or under `xcross:` in `pubspec.yaml`. Doctor reads it too.
`iosApp/` at the project root | | Used when it looks like an iOS app.
A single `<dir>/iosApp/` one level down | | Such as `app/iosApp/` beside `app/shared/`.
```

A folder only counts as an iOS app when it holds an `.xcodeproj`, `Configuration/Config.xcconfig`, an `Info.plist` (also `iosApp/Info.plist` inside it) or a SwiftUI host source. That keeps xcross's own `iosApp/.build` output from shadowing the real app. Hidden folders and `build` are skipped in the nested search, and two nested candidates are ambiguous, so neither is used.

> [!WARNING]
> A configured path that does not exist fails the build (`iOS app directory ... does not exist`) instead of falling back to another app. Paths are relative to the project root, or absolute, and may live outside it.

## App identity and settings

xcross reads the app target of the `*.xcodeproj` in the iOS app folder, for `Debug` or (with `--configuration release`) `Release`. Layers apply in Xcode's order:

```flow vertical
settings | `Configuration/Config.xcconfig` | lowest, only when the project does not reference it
archive | Project xcconfig | then project build settings
layers | Target xcconfig | then target build settings
check | Resolved settings | `$(inherited)`, `$(VAR)` and `${VAR}` expanded
```

Without an Xcode project, `Configuration/Config.xcconfig` alone is used.

| Setting                                             | Used for               | Fallback                                                                                                                                                                                                          |
| --------------------------------------------------- | ---------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `PRODUCT_BUNDLE_IDENTIFIER`                         | `CFBundleIdentifier`   | `com.example.<project>` (folder name, letters and digits only, lowercased, else `kmpapp`)                                                                                                                         |
| `PRODUCT_NAME`                                      | app name               | the app target's name. With only `Config.xcconfig`: `TARGET_NAME`, else `Runner`. With no iOS settings, or a value that expands to nothing: the folder name's letters and digits joined by spaces, else `Kmp App` |
| `MARKETING_VERSION`                                 | short version          | `1.0`                                                                                                                                                                                                             |
| `CURRENT_PROJECT_VERSION`                           | build number           | `1`                                                                                                                                                                                                               |
| `INFOPLIST_FILE`                                    | the app's `Info.plist` | none                                                                                                                                                                                                              |
| `TARGETED_DEVICE_FAMILY` and asset catalog settings | app assembly           | none                                                                                                                                                                                                              |

Modifiers `:rfc1034identifier`, `:c99extidentifier`, `:lower` and `:upper` work as in Xcode. `--bundle-id` and `--app-name` override the result.

The files of the target's Copy Bundle Resources phase (fonts, JSON, sounds, `.lproj` folders, asset catalogs) are copied into the app. `Preview Content` is left out. Missing files and storyboards without a compiled `.storyboardc` are skipped with a warning.

## xcross_project.yaml

Project settings live in `xcross_project.yaml` at the project root. When it does not exist, xcross reads the `xcross:` section of `pubspec.yaml`. A Compose project with neither gets a new `xcross_project.yaml` the first time xcross saves a choice. Edits keep comments and the rest of the file.

```yaml
# xcross_project.yaml
ios_app_dir: mobile/ios   # iOS app folder, relative to the project root
bundle_id: original       # or prefixed: saved on the first device run
```

| Key           | Values                   | Set by                       |
| ------------- | ------------------------ | ---------------------------- |
| `ios_app_dir` | path                     | you                          |
| `bundle_id`   | `original` or `prefixed` | the first-run prompt, or you |

`XCROSS_BUNDLE_ID=original|prefixed` overrides `bundle_id` for one run. See [App ID on first device run](cli.md#app-id-on-first-device-run) and [Bundle identity](bundle-identity.md).

## Troubleshooting

<details>
<summary>No settings.gradle.kts found</summary>

Run xcross from the Gradle root, the folder with `settings.gradle.kts` or `settings.gradle`. Doctor reports `No settings.gradle.kts or settings.gradle in the current directory.`

</details>

<details>
<summary>No KMP module with iosArm64() + binaries.framework found</summary>

Declare the iOS target and a `binaries.framework` block in the module's build file. For `--target-platform simulator` the target is `iosSimulatorArm64()`.

</details>

<details>
<summary>The app is signed as com.example.something</summary>

xcross did not find a bundle id. Either the iOS app folder was not detected, or `PRODUCT_BUNDLE_IDENTIFIER` expands to nothing, for example `${BUNDLE_ID}${TEAM_ID}` from an uncommitted xcconfig. The warning names the undefined settings. Point at the folder or pass the id:

```sh
xcross compose build --ios-app-dir app/iosApp
xcross compose build --bundle-id com.acme.notes
```

</details>

<details>
<summary>--entry swift: no SwiftUI @main App found</summary>

The iOS app folder has no `@main ... : App` type. Check the `iOS app` row of `xcross compose doctor`, then set `--ios-app-dir` or `ios_app_dir`.

</details>

## Related

```cards
play | Build and run | Commands, flags and the watch loop. | compose-run.md
code | SwiftUI host | Which Swift files compile, imports and packages. | compose-swiftui.md
key | Bundle identity | Original or `XCR-` prefixed App IDs. | bundle-identity.md
settings | Configuration | User-level config, roots and tools. | configuration.md
```
