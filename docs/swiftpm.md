---
title: SwiftPM
description: How xcross resolves, builds and embeds Swift packages for iOS on Linux and Windows, with no Xcode and no changes to your Package.swift.
---

Flutter plugins with a `Package.swift`, and the Swift packages a Compose SwiftUI host declares, are built by one shared SwiftPM engine. It runs the real `swift build` against the [Darwin SDK](darwin-sdk.md), then lays the results out the way Xcode would.

```flow
package | Stage | aggregate `Package.swift`
download | Resolve | `swift package resolve`
wrench | Fix per host | manifest compiler
cpu | Build | `swift build` for iOS
layers | Assemble | frameworks, bundles, stubs
smartphone | Embed | `.app/Frameworks`
```

```cards
check | Native resolution | SwiftPM resolves the whole graph itself. URL dependencies are not cloned or rewritten by xcross.
lock | Your files untouched | Host fixes are applied while manifests are evaluated, never written into `Package.swift`.
archive | Binary targets | `.xcframework` artifacts are verified, sliced and cached per device or simulator.
shield | Xcode-shaped output | Dynamic products become frameworks, static frameworks get stubs, back-deploy dylibs are embedded.
```

## When it runs

```matrix
 | Flutter | Compose
What | Plugins with `Package.swift` or supported podspecs | Packages in the app target of `iosApp/*.xcodeproj`
Built into | Runner (static plugin aggregate) | `XcrossHostPackages.framework`
Pinned by | plugin manifests or pod constraints and applicable `ios/Podfile.lock` pins | Xcode's `Package.resolved`
Commands | `xcross flutter build`, `xcross flutter run` | `xcross compose build`, `compose run`
```

For Flutter iOS builds without `ios/Podfile` on Windows and Linux, xcross resolves [plugin pod dependencies](flutter-plugins.md#cocoapods-only-plugins) before SwiftPM runs. Compose skips packages used only by test or extension targets. Project Podfiles use [CocoaPods](requirements.md#cocoapods) separately.

## The workspace

Every project gets a workspace keyed by the first 16 hex digits of the SHA-256 of its canonical path:

```text
<cache>/xcross/swiftpm/
  <key>/                      device builds
  <key>-simulator/            simulator builds
    plugins/                  staged packages + aggregate Package.swift
    scratch/                  SwiftPM --scratch-path (checkouts, .build)
    binary-artifacts/         per-project fallback for binary targets
  binary-artifacts-v1/        shared, content-addressed xcframework store (device)
  binary-artifacts-simulator-v1/
  gate-evidence-v2/           cached build identities and capability probes
```

`<cache>/xcross` is `${XDG_CACHE_HOME:-~/.cache}/xcross` on Linux and macOS and `%LOCALAPPDATA%\xcross` on Windows. When `XCROSS_CACHE_DIR` is set, it replaces `<cache>/xcross` entirely, so workspaces land in `$XCROSS_CACHE_DIR/swiftpm/`.

```sh
xcross flutter clean     # this project's native-asset and SwiftPM build caches, device and simulator
xcross compose clean     # Compose build output and Kotlin/Native caches
```

Shared caches (the binary artifact store, macro server, checkouts of other projects) survive a project clean.

## How a build goes

```steps
Stage | | An aggregate `Package.swift` groups the staged packages. Flutter uses a static library for Runner and a separate dynamic product only to derive linker flags. Compose uses a dynamic library.
Resolve | | `swift package resolve` with non-interactive git. Transient network errors and known Windows SwiftPM crashes are retried, 3 attempts with backoff.
Normalize checkouts | | Symlinks are materialized where the host cannot make them, CRLF checkouts are restored to repository bytes.
Prepare binaries | | Each binary target's xcframework is validated and the one arm64 slice for the build platform is published.
Build | | `swift build` with the Darwin Swift SDK, the deployment target, the [Apple tool shims](native-toolchain.md) and the [macro server](swift-macros.md).
Assemble and embed | | Dylibs become frameworks, resource bundles and privacy manifests are copied, back-deployment libraries are added.
```

<details>
<summary>The manifest compiler (host fixes without editing Package.swift)</summary>

SwiftPM compiles every `Package.swift` with the compiler named by `SWIFT_EXEC_MANIFEST`. xcross points it at a shim (`xcross-manifest-swiftc`) which applies host fixes to the manifest source in an overlay and then calls the real compiler. Fixes include:

- Removing host-only guards (`#if os(macOS)`) from functions that build SwiftPM graph arrays, so iOS targets are visible on Linux and Windows.
- Rewriting Clang-style `-Wl,<arg>` linker settings to arguments the Swift driver accepts.
- Keeping `.package(path:)` unnamed for manifests older than swift-tools-version 5.2.

The configuration travels through `XCROSS_MANIFEST_COMPILER` and `XCROSS_MANIFEST_POLICY`. You never set these yourself.

</details>

<details>
<summary>Git never waits for a password</summary>

Resolve runs with `GIT_TERMINAL_PROMPT=0`, empty `GIT_ASKPASS` and `SSH_ASKPASS` with `SSH_ASKPASS_REQUIRE=never`, `GCM_INTERACTIVE=never`, `GCM_PROVIDER=none` and an SSH `BatchMode=yes` command. A moved or private dependency fails with SwiftPM's own diagnostic instead of hanging on an invisible prompt. Resolve and build are not bounded by wall clock: a cold graph the size of firebase-ios-sdk is slow, not stuck.

</details>

## Binary targets and xcframeworks

```flow
download | Download / local zip | SwiftPM artifact
shield | Inspect | ZIP limits, one root plist
eye | Pick slice | arm64 iOS device or simulator
archive | Store | content-addressed, shared
package | Link + embed | framework or stub
```

The archive is checked before anything is extracted: valid ZIP, no duplicate or case-colliding paths, size and entry limits, exactly one `Info.plist` at the xcframework root, and exactly one eligible arm64 library for the platform being built. Extracted slices are published into the shared store, so a second project or a rebuild reuses them. A damaged extraction is recovered from the archive.

Static binary frameworks are embedded the way Xcode 26.6 does it. The code is linked into the app, and `Frameworks/<Name>.framework` gets a stub dylib (no symbols, only libSystem), the slice's `Info.plist` and its resources, including `PrivacyInfo.xcprivacy`. App Store Connect reads SDK privacy manifests from there (ITMS-91061). An xcframework of plain libraries (`.a` plus headers) is not embedded.

## Source fallback and repair

Some binary products cannot be linked as shipped on a given host. On Windows, manifests resolve with `EXPERIMENTAL_SPM_BUILDS=1`, so a product such as sentry-cocoa's `Sentry` builds from its source targets plus a synthesized `_xcross_<Product>` target. xcross then:

- keeps a compatibility directory under `<scratch>/checkouts/<package>/.xcross/_xcross_<Product>`,
- adds a dependency-scoped Clang module when the fallback no longer emits a module a consumer imports,
- injects the matching `import` lines where a package needs its Swift half beside its Objective-C module,
- still embeds a stub `<Product>.framework` with the privacy manifest, as Xcode would for the static binary.

Swift interop targets that fail mid-build are re-planned and retried with stable flags, and fallback module names stay the same across rebuilds so incremental builds stay incremental.

## Deployment target

```steps
Project | | `IPHONEOS_DEPLOYMENT_TARGET` from the iOS Xcode project, else `MinimumOSVersion` from `ios/Flutter/AppFrameworkInfo.plist`, else `13.0`.
Plugin floors | | The `.iOS(...)` platform versions declared in every plugin's `Package.swift`.
Highest wins | | The build uses the highest of all of them for the target triple and the minimum-version flag.
```

Compose follows the app target's `IPHONEOS_DEPLOYMENT_TARGET` when it is above 15.0.

### Swift back-deployment libraries

A Swift module built for an older iOS links some runtime features through `@rpath`. xcross embeds those libraries in `.app/Frameworks` like Xcode's "Copy Swift Standard Libraries" step, taken from the Darwin SDK and thinned to the app's own slices:

| Library                           | Needed below                            | From                |
| --------------------------------- | --------------------------------------- | ------------------- |
| `libswiftCompatibilitySpan.dylib` | iOS 26 (`Span`, swift-collections 1.2+) | `usr/lib/swift-6.2` |
| `libswift_Concurrency.dylib`      | iOS 15                                  | `usr/lib/swift-5.5` |

> [!WARNING]
> SDKs installed before back-deployment support lack these files. The build warns `The app links the Swift back-deployment libraries …, which the installed Darwin SDK does not carry` and the app crashes on older iOS. Re-run `xcross sdk install` once.

## Products, the Xcode way

- Every `lib<Product>.dylib` from `swift build` is embedded as `<Product>.framework`, because the App Store rejects loose dylibs in `Frameworks/` (ITMS-90171). Its `Info.plist` matches what Xcode 26.6 writes: `FMWK`, version 1.0 (1), the package's `MinimumOSVersion`, `UIDeviceFamily` 1 and 2.
- Resource bundles (`<Package>_<Target>.bundle`) are copied from their sources, only for linked targets. `.xib` resources are compiled to `.nib`, `.lproj` casing is restored, and Windows checkouts keep repository line endings.
- Objective-C plugin packages link with `-ObjC` and the lld compatibility flags that keep category and stub symbols.

## Windows specifics

<details>
<summary>Clang module locks, warm-up, and junction gates</summary>

Clang's implicit module lock files deadlock competing frontends on Windows, so they are disabled. Without them every parallel frontend that imports `UIKit` would build `UIKit.pcm` and its closure itself, racing on the same files (`module 'UIKit' is defined in both`). A generated warm-up target pre-builds the SDK's Clang modules in one process first, and a build that still loses a race is retried.

Windows cannot always create symlinks, so xcross probes whether directory junctions work for two artifact layouts, the SwiftPM artifact directory and the package-local one (the gate modes `swiftPmArtifact` and `packageLocalArtifact`). The verdicts and build identities are cached under `gate-evidence-v2/` per toolchain, SDK and platform, and copies are used where junctions are not trusted. Deep checkouts go through git with `core.longpaths=true` so `MAX_PATH` never breaks discovery.

</details>

## Knobs

| Setting                               | Effect                                                                                |
| ------------------------------------- | ------------------------------------------------------------------------------------- |
| `XCROSS_CACHE_DIR`                    | Move the whole xcross cache, including SwiftPM workspaces and the artifact store.     |
| `IPHONEOS_DEPLOYMENT_TARGET`          | In your Xcode project. Raises the deployment target for every package.                |
| `toolchains.llvm`, `toolchains.swift` | Which LLVM and Swift build the packages. See [Native toolchain](native-toolchain.md). |
| `tools.OpenAppleMacrosServer`         | Alternative [Swift macro](swift-macros.md) server.                                    |
| `xcross flutter clean`                | Drop this project's SwiftPM workspace.                                                |

## Troubleshooting

<details>
<summary>Resolve fails after "Computed …" with no reason</summary>

SwiftPM writes the real diagnostic to stdout. xcross reports both streams, so scroll up for the first `error:`. A private or moved repository fails immediately because git prompts are disabled. Make it reachable without interaction (SSH agent or credential helper), then rebuild.

</details>

<details>
<summary>"SwiftPM XCFramework must contain exactly one eligible arm64 iOS … library"</summary>

The package's xcframework has no arm64 slice for the platform you build (device or simulator), or has several. Update the package to a release that ships an iOS arm64 slice.

</details>

<details>
<summary>"SwiftPM binary artifact is not a valid ZIP"</summary>

A download was truncated or the URL served an HTML page. Run `xcross flutter clean` and rebuild. If it persists, open the artifact URL from `Package.swift` in a browser.

</details>

<details>
<summary>Windows: "could not build Objective-C module 'UIKit'"</summary>

A module cache race. Rebuilds retry it automatically. If it keeps failing, run `xcross flutter clean` and build again.

</details>

<details>
<summary>"Native assets require an installed Darwin SDK"</summary>

Run `xcross sdk install <Xcode.xip|Xcode.app>` first. See [Darwin SDK](darwin-sdk.md).

</details>

<details>
<summary>App crashes at launch on older iOS with a missing libswift dylib</summary>

The Darwin SDK predates back-deployment support. Re-run `xcross sdk install` and rebuild.

</details>

## Related

```cards
flutter | Flutter plugins | Which plugins build through SwiftPM. | flutter-plugins.md
layers | Compose SwiftUI | Swift packages in a SwiftUI host. | compose-swiftui.md
code | Swift macros | SwiftUI and `#Preview` macros. | swift-macros.md
cpu | Native toolchain | clang, `ld64.lld`, shims. | native-toolchain.md
```
