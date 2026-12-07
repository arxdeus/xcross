---
title: Flutter plugins
description: How xcross compiles Swift Package Manager iOS plugins on Windows and Linux into one dylib, registers them, and what to do about CocoaPods-only plugins.
---

Swift Package Manager iOS plugins build on Windows, Linux and macOS. Their native code is compiled against the extracted Darwin SDK into a single `Frameworks/libFlutterPluginsGenerated.dylib` and registered by a generated registrant, with no Xcode and no CocoaPods.

```matrix
Plugin ships | Result
`ios/<name>/Package.swift` | built and registered
`darwin/<name>/Package.swift` (`sharedDarwinSource: true`) | built and registered
Both `Package.swift` and a podspec | built through SwiftPM
Only `<name>.podspec` | **skipped with a warning**
Dart-only, FFI-only, or `dartPluginClass` | no native build needed, Dart registrant runs
```

```cards
layers | One aggregate dylib | Every SwiftPM plugin links into `libFlutterPluginsGenerated.dylib`.
check | Generated registrant | A Swift `GeneratedPluginRegistrant` mirroring Flutter's own.
shield | Availability guards | Plugin classes annotated for a newer iOS are registered behind `#available`.
alert | CocoaPods | Not supported. Prefer plugin releases with a `Package.swift`. | #cocoapods-only-plugins
```

## Usage

Nothing to configure. Add plugins to `pubspec.yaml` as usual and build:

```sh
flutter pub add shared_preferences url_launcher
xcross flutter run
```

The build shows a dedicated step, and warnings for anything it could not include:

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross flutter build</div>

```text
✓ Building native assets
! Plugin "legacy_plugin" only ships a CocoaPods podspec (no ios/legacy_plugin/Package.swift); its native iOS code will not be included. xcross only supports Swift Package Manager plugins.
✓ Building Flutter plugins (Swift Package Manager)
✓ Compiling Runner
```

</div>

## How plugins are built

```flow
eye | Discover | `.flutter-plugins-dependencies`
layers | Stage | wrapper packages + host-fixed manifests
cpu | swift build | Darwin SDK, arm64 iOS
package | Link | `libFlutterPluginsGenerated.dylib`
check | Register | generated registrant, runner calls it
```

```steps
Discover | | xcross reads `.flutter-plugins-dependencies` and, for each iOS plugin, its own `pubspec.yaml`: `pluginClass`, `sharedDarwinSource`, and whether `ios/` (or `darwin/`) holds `<name>/Package.swift` or `<name>.podspec`.
Stage a workspace | | A per-project SwiftPM workspace in the xcross cache gets two wrapper packages: `FlutterFramework` (links or, on Windows, copies the engine's `Flutter.xcframework`) and `Plugins`, whose product `FlutterPluginsGenerated` depends on every plugin package.
Fix manifests for the host | | Plugin packages are staged through an overlay. Their `Package.swift` is never edited in place. An xcross manifest compiler applies host fixes (linker flags, Windows CRT imports) to every manifest SwiftPM evaluates. Only differing files are rewritten, so SwiftPM's incremental state stays warm.
Resolve and build | | SwiftPM resolves the whole plugin graph itself, including URL dependencies and binary targets, then `swift build` compiles against the Darwin SDK for the project's iOS deployment target.
Embed | | The dylib and any dynamic products and XCFrameworks go to `Frameworks/`. A Mach-O rewriter fixes install names and rpaths so they resolve inside the `.app`. Plugin resource bundles (privacy manifests included) are copied the way Xcode does.
Register | | The xcross runner calls the generated registrant after the Flutter engine starts.
```

<details>
<summary>The generated registrant</summary>

`Plugins/Sources/FlutterPluginsGenerated/GeneratedPluginRegistrant.swift` imports each plugin module and, for every `pluginClass`, does what Flutter's registrant does:

```swift
if let registrar = registry.registrar(forPlugin: "FLTSharedPreferencesPlugin") {
    FLTSharedPreferencesPlugin.register(with: registrar)
}
```

It is isolated to the main actor, so plugins whose `register(with:)` is `@MainActor` compile. Plugins without a native `pluginClass` (facades like `path_provider`, pure-Dart or FFI-only packages) stay SwiftPM dependencies but get no import or registration call.

With `-v`, the registrant logs each step to the device log: `[xcross] registered plugin <name> (<class>)`, failures, and a registration summary.

Dart-side plugins that register through `dartPluginClass` are handled by the generated Dart plugin registrant, as in `flutter build`, so federated plugins work at first use.

</details>

<details>
<summary>Plugin class availability scanning</summary>

Some plugin classes are annotated for a newer iOS than the package's minimum deployment target. Calling them unguarded would not compile. xcross scans the plugin's Swift and Objective-C sources (and the headers and Swift interfaces of the arm64 iOS device slice of any XCFramework it ships, including ones SwiftPM downloaded into the staged package) for annotations attached directly to the plugin class declaration:

- Swift `@available(iOS 17, *)` or `@available(iOS, introduced: 17.0)`
- Objective-C `API_AVAILABLE(ios(17.0))`

The highest version found wraps the registration:

```swift
if #available(iOS 17.0, *) {
    // register
}
```

On older iOS the plugin is skipped (logged as `requires iOS <version>` with `-v`). xcross never guesses from the package's deployment target, which can be lower than the class's API.

</details>

<details>
<summary>Swift runtime back-deployment libraries</summary>

Like Xcode's "Copy Swift Standard Libraries" step, when the app or one of its frameworks links a back-deployment library through `@rpath` (such as `libswiftCompatibilitySpan.dylib`, which packages using `Span` need below iOS 26), it is copied from the Darwin SDK into `Frameworks/`. SDKs installed by older xcross versions lack these libraries, and the build warns: re-run `xcross sdk install` once.

</details>

<details>
<summary>Windows specifics</summary>

- `Flutter.xcframework` is copied rather than symlinked, because symlinks commonly need Developer Mode or elevation.
- The SDK Clang modules plugins import (such as `UIKit`) are built once before the parallel build, and a build that still loses a module cache race is retried.
- A `swift package resolve` that crashes with an access violation on large plugin graphs is retried.

</details>

## Limits

### CocoaPods-only plugins

xcross does not run CocoaPods. A plugin that ships only `ios/<name>.podspec` builds without its native code, with this warning:

```text
Plugin "<name>" only ships a CocoaPods podspec (no ios/<name>/Package.swift); its native iOS code will not be included. xcross only supports Swift Package Manager plugins.
```

The build does not fail, matching Flutter's own tool. The Dart side is still compiled, so calls into that plugin's method channel will not get an answer. Upgrade to a release that includes `ios/<package_name>/Package.swift`. Most first-party and popular plugins already do.

### AppDelegate and SceneDelegate

The runner is xcross's own Objective-C `FlutterAppDelegate` shim. Your `ios/Runner/AppDelegate.swift` and `SceneDelegate.swift` are **not compiled**.

> [!TIP]
> Move native SDK setup into a SwiftPM plugin, or initialize from Dart. For example `firebase_core` initializes from Dart, and `GoogleService-Info.plist` is still copied as a resource.

### Other limits

- Only arm64 iOS device slices of binary frameworks are used.
- Changing the Swift toolchain invalidates the Darwin SDK and plugin builds. Re-run `xcross sdk install`, then `xcross flutter clean`. See [Darwin SDK](darwin-sdk.md).
- Native plugin code is not hot reloaded. Rebuild with `xcross flutter run`.

## Troubleshooting

<details>
<summary>Black screen, or a plugin call never returns</summary>

A plugin's native code is missing. Look for one of these build warnings:

- `only ships a CocoaPods podspec`: see [CocoaPods-only plugins](#cocoapods-only-plugins).
- `declares native iOS code but no ios/<name>/Package.swift or ios/<name>.podspec was found under <path>; its plugin channels will not respond at runtime.` The plugin's pubspec has a native `pluginClass`, but its sources are not where Flutter expects them. Check the package version, or `sharedDarwinSource` for plugins that use `darwin/`.

Run with `-v` and read the `[xcross]` plugin registration lines in the device log.

</details>

<details>
<summary>"Darwin Swift SDK not found"</summary>

Plugins compile against the extracted SDK. Install it:

```sh
xcross sdk install ~/Downloads/Xcode.xip
```

</details>

<details>
<summary>Plugin build stuck failing after a toolchain or plugin change</summary>

Clear the project's SwiftPM workspace and native asset caches, then rebuild:

```sh
xcross flutter clean
xcross flutter run
```

</details>

<details>
<summary>"call to main actor-isolated static method 'register(with:)'"</summary>

Fixed in xcross 2.1.3, where the registrant became main-actor isolated. Update with `xcross update`.

</details>

## Related

```cards
layers | SwiftPM engine | Resolution, staging, caching, shared with Compose. | swiftpm.md
cpu | Native toolchain | Swift, clang, ld64.lld on your host. | native-toolchain.md
archive | Darwin SDK | The SDK plugins compile against. | darwin-sdk.md
package | flutter build | Where the dylib ends up. | flutter-build.md
```
