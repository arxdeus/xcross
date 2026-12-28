---
title: SwiftUI host apps
description: Build a SwiftUI @main app around your KMP framework, with its Swift sources, SDK imports and Swift packages, without Xcode.
label: SwiftUI host
---

A Compose project often ships a small SwiftUI app in `iosApp/` that imports the KMP framework. xcross compiles that host with `swiftc`, builds the Swift packages its Xcode project declares, and embeds them the way Xcode would.

```flow
code | `@main` App | in the iOS app folder
archive | Swift sources | app target or folder scan
eye | Import check | SDK + packages, before Kotlin
package | SwiftPM | `AppPackageDependencies.framework`
smartphone | `.app` | host + KMP framework
```

```cards
code | Any SDK module | `SwiftUI`, `UIKit`, `CoreMotion`, `AVFoundation`, `MapKit` and the rest of the installed Darwin SDK.
package | Swift packages | Remote, local, C targets, resources and binary targets from the app target.
eye | Early failures | A missing import fails with `file:line` before the Kotlin compile.
package | CocoaPods | Install pods from iosApp/Podfile. | requirements.md#cocoapods
```

## When the host is used

The default `--entry auto` builds the SwiftUI host whenever the [iOS app folder](compose-project.md#the-ios-app-folder) has one, even if the module also has a Kotlin `ComposeUIViewController` entry. `--entry swift` requires it. `--entry kotlin` ignores it.

```swift
import SwiftUI
import ComposeApp           // the KMP framework baseName

@main
struct iOSApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
```

The host is any `struct`, `class`, `enum` or `actor` marked `@main` that conforms to `App` or `SwiftUI.App`. Comments and strings are ignored.

## Which Swift files compile

```flow vertical
archive | Xcode app target | Compile Sources phase + synchronized folders
alert | Missing or unparsable | warning, then fall back
eye | Folder scan | every `.swift` in the iOS app folder, minus skipped folders
check | One `@main` | the shallowest wins, others named in a warning
```

xcross prefers the app target of the `*.xcodeproj` in the iOS app folder: its Compile Sources phase and its synchronized folders. That is exactly what Xcode compiles.

It falls back to scanning the folder when the project cannot be parsed, or when the target lists no Swift sources. A target that lists files missing on disk gets a warning naming them.

The scan skips:

- hidden folders, `build`, `DerivedData`, `SourcePackages`, `checkouts`, `Carthage`
- `Preview Content`, unit and UI test folders
- nested Swift packages (folders with their own `Package.swift`)

> [!IMPORTANT]
> Two `@main` App files at the same depth fail the build: ``Found multiple SwiftUI `@main` App files in <dir>: ... Keep one `@main`, add the app .xcodeproj so its app target decides, or pass --ios-app-dir.`` Without this rule, a package checkout such as `lottie-spm` inside the app folder was compiled as the app.

## Swift import scanning

xcross reads every `import` of the host and checks it before Kotlin compiles. The scanner is a small Swift lexer, not a regex, and was tested against `swiftc -frontend -dump-parse`.

| Swift                                                                     | Understood as                   |
| ------------------------------------------------------------------------- | ------------------------------- |
| `import CoreMotion`                                                       | required module                 |
| `@testable import X`, `@preconcurrency import X`                          | required, attributes allowed    |
| `public import X` (and `internal`, `private`, `fileprivate`, `package`)   | required, Swift 6 access levels |
| `import struct CoreImage.CIColor`                                         | required module `CoreImage`     |
| `import UIKit.UIGestureRecognizerSubclass`                                | submodule of `UIKit`            |
| anything inside `#if ... #endif`                                          | optional, never fails the build |
| `import` in comments, strings, raw strings or identifiers like `importer` | ignored                         |

Wrap optional dependencies in `#if canImport(Module)`:

```swift
#if canImport(FirebaseCore)
import FirebaseCore
#endif
```

### Where a module can come from

```cards
cpu | Darwin SDK | Every module the installed SDK provides, indexed the way the build sees it.
kotlin | KMP framework | The framework `baseName`.
package | Swift packages | Products and targets of the packages the app target uses.
```

Implementation-detail modules are rejected with a hint, as `swiftc` requires. For example `SwiftUICore` reports `implementation detail of SwiftUI, import SwiftUI instead`.

### When the check runs

```matrix
Package modules known up front? | Check before download | Check after `swift build` | Doctor shows
yes: no packages, only local ones, or remote ones already fetched | yes | yes | failure
no: a remote package not fetched yet | skipped for unknown modules | yes | warning
```

A remote package can bring in modules beyond its product names. Product `FirebaseAnalytics` makes `FirebaseCore` importable, as in Xcode. So an import only such a package could provide is checked right after the packages build, never rejected early.

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross compose build</div>

```text
Swift sources import modules that neither the Darwin SDK nor the declared Swift packages provide:
  - Lottie (imported at iosApp/iosApp/ContentView.swift:3)
Neither the Darwin SDK at ... nor the Swift packages of iosApp/iosApp.xcodeproj provide them. Add the package to the app target in Xcode. Wrap optional imports in `#if canImport(Module)`, or build just the framework with `xcross compose build --framework`.
```

</div>

## Swift packages

xcross builds the packages that the **application** targets of the `*.xcodeproj` bundles directly in the iOS app folder depend on. It uses the same SwiftPM engine as Flutter plugins. See [SwiftPM](swiftpm.md).

```steps
Read the Xcode project | | `XCRemoteSwiftPackageReference` and `XCLocalSwiftPackageReference`, plus folder-referenced local packages.
Pin versions | | Xcode's `Package.resolved` from the workspace or the project's embedded workspace.
Stage one aggregate package | | `AppPackageDependencies`, rewritten only when its content changes.
Build | | `swift build`, incremental. Shown as `Building Swift packages (N packages)`.
Link and embed | | `Frameworks/AppPackageDependencies.framework`, binary frameworks beside it, resource bundles in the app root.
```

Supported requirement kinds: exact version, up to next major, up to next minor, version range, branch and revision.

| Detail                       | Behavior                                                                                     |
| ---------------------------- | -------------------------------------------------------------------------------------------- |
| Test and extension targets   | Their packages are skipped.                                                                  |
| Several `.xcodeproj` bundles | Merged. The same package must use the same reference in each, or the build fails.            |
| Deployment target            | The app uses the active configuration's `IPHONEOS_DEPLOYMENT_TARGET` (minimum 15.0), even without packages. |
| C targets                    | Module maps are passed to `swiftc` with `-fmodule-map-file`.                                 |
| Removed packages             | A changed package graph wipes old products so stale bundles are not shipped.                 |
| Back-deployment dylibs       | Swift runtime compatibility libraries linked through `@rpath` are embedded in `Frameworks/`. |

> [!WARNING]
> Packages build in SwiftPM's debug configuration for every build configuration, as Flutter plugins do. `--configuration release` optimizes Kotlin, not the packages.

> [!NOTE]
> The Xcode project is looked up only directly in the iOS app folder. A project kept elsewhere contributes no packages unless `--ios-app-dir` or `ios_app_dir` points there.

## Troubleshooting

<details>
<summary>The app shows only the text of a package name</summary>

An older xcross compiled a package checkout as the app. Current versions read the app target's sources. Run `xcross compose doctor` and check the `iOS app` row, and keep only one `@main` App.

</details>

<details>
<summary>implementation detail of SwiftUI, import SwiftUI instead</summary>

Replace `import SwiftUICore` with `import SwiftUI`. `swiftc` rejects direct imports of implementation-detail modules.

</details>

<details>
<summary>Swift package "X" is referenced differently by the Xcode projects</summary>

Two `.xcodeproj` bundles in the iOS app folder point at the same package with different URLs, paths or requirements. Make them identical.

</details>

<details>
<summary>Swift package product "X" names no package</summary>

A product added from a local folder reference must be declared by exactly one local `Package.swift` with `.library(name: "X", ...)`. Fix the package manifest or re-add the package in Xcode.

</details>

<details>
<summary>My app uses CocoaPods</summary>

Put the Podfile in the SwiftUI host directory (usually `iosApp/`) and [set up CocoaPods](requirements.md#cocoapods). To skip the host, build only the Kotlin framework and link it yourself:

```sh
xcross compose build --framework
```

</details>

## Related

```cards
settings | Project detection | Entry points and the iOS app folder. | compose-project.md
play | Build and run | Commands and the watch loop. | compose-run.md
package | SwiftPM | The engine shared with Flutter plugins. | swiftpm.md
layers | Darwin SDK | Where SDK modules come from. | darwin-sdk.md
```
