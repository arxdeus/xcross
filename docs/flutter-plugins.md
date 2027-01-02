---
title: Flutter plugins
description: How Flutter iOS builds on Windows and Linux discover, compile and register SwiftPM and CocoaPods plugins.
---

**With `ios/Podfile`**, xcross runs [CocoaPods](requirements.md#cocoapods) in `ios/`. Keep Flutter's `podhelper` calls in the Podfile. Plugins installed through CocoaPods are not registered a second time through Swift Package Manager (SwiftPM).

**Without `ios/Podfile`**, xcross builds native Flutter iOS plugins on Windows and Linux through SwiftPM. It uses the plugin's own manifest when available. Otherwise, it can generate a Swift package from a supported CocoaPods podspec. You don't need Ruby or `pod install` for this step.

```matrix
Plugin ships | Result
`ios/<name>/Package.swift` | built and registered
`darwin/<name>/Package.swift` (`sharedDarwinSource: true`) | built and registered
Both `Package.swift` and a podspec | built through SwiftPM
`<name>.podspec.json` or `<name>.podspec` in `ios/` or shared `darwin/` | translated to SwiftPM if supported, JSON preferred
Dart-only plugin | no native registration needed
```

```cards
layers | Static linking | Runner links the plugin aggregate directly.
check | Generated registrant | A Swift `GeneratedPluginRegistrant` mirroring Flutter's own.
shield | Availability guards | Plugin classes annotated for a newer iOS are registered behind `#available`.
alert | CocoaPods | Supported plugin inputs and limits. | #cocoapods-only-plugins
```

## Usage

Add plugins to `pubspec.yaml` as usual. The same build command handles both formats:

```sh
flutter pub add shared_preferences url_launcher
xcross flutter build
```

## How plugins are built

```flow
eye | Discover | `.flutter-plugins-dependencies`
layers | Stage | wrapper packages + host-fixed manifests
cpu | swift build | Darwin SDK, arm64 iOS
package | Link | static plugin aggregate into Runner
check | Register | generated registrant, runner calls it
```

```steps
Discover | | xcross reads `.flutter-plugins-dependencies` and, for each iOS plugin, its own `pubspec.yaml`: `pluginClass`, `sharedDarwinSource`, and whether `ios/` (or `darwin/`) holds `<name>/Package.swift` or a podspec.
Stage a workspace | | A per-project SwiftPM workspace in the xcross cache gets two wrapper packages: `FlutterFramework` (links or, on Windows, copies the engine's `Flutter.xcframework`) and `Plugins`, whose product `FlutterPluginsGenerated` depends on every plugin package.
Fix manifests for the host | | Plugin packages are staged through an overlay. Their `Package.swift` is never edited in place. An xcross manifest compiler applies host fixes (linker flags, Windows CRT imports) to every manifest SwiftPM evaluates. Only differing files are rewritten, so SwiftPM's incremental state stays warm.
Resolve and build | | After xcross stages any pods, SwiftPM resolves the package graph, including URL dependencies and binary targets, then `swift build` compiles against the Darwin SDK for the project's iOS deployment target.
Link and embed | | Runner links `FlutterPluginsGenerated` statically. Dynamic dependencies still go to `Frameworks/`. A Mach-O rewriter fixes install names and rpaths so they resolve inside the `.app`. Plugin resource bundles (privacy manifests included) are copied the way Xcode does.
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

With `-v`, the registrant logs each step to the device log: `[Runner] registered plugin <name> (<class>)`, failures, and a registration summary.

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

The following limits apply only to the Flutter podspec adapter on Windows and Linux **without `ios/Podfile`**.

For example, a plugin named `example_plugin` can supply `ios/example_plugin.podspec` with literal build inputs:

```ruby
Pod::Spec.new do |s|
  s.name = 'example_plugin'
  s.version = '1.0.0'
  s.source_files = 'Classes/**/*.{h,m,swift}'
  s.dependency 'Flutter'
  s.dependency 'ExampleKit', '~> 2.0'
end
```

`ExampleKit` is a placeholder for a native dependency. xcross supplies Flutter and reuses discovered plugin packages. For other pods, including transitive dependencies:

- **Local:** xcross looks for sources in `ios/Pods/ExampleKit` and metadata in `ios/Pods/Local Podspecs/ExampleKit.podspec.json` or `ExampleKit.podspec.json` / `ExampleKit.podspec` inside the source directory. Without local metadata, installed sources need a version in `ios/Podfile.lock` so xcross can fetch the matching spec.
- **Remote:** xcross uses the public CocoaPods CDN for specs and caches downloaded sources. Supported sources are HTTPS ZIP or tar.gz archives and tagged HTTPS GitHub repositories without submodules.
- **Versions:** numeric pins from the `PODS` section of `ios/Podfile.lock` must agree with the dependency constraints and installed specs. A conflict can fail the build.

Supported inputs include source and header patterns, iOS deployment targets, system frameworks and libraries, resources, resource bundles, vendored XCFrameworks and vendored `.framework` directories with an arm64 iOS slice. A `.framework` built only for arm64 devices cannot be used in a simulator build. Standalone vendored libraries are not supported. Mixed Objective-C and Swift targets that depend on each other can fail to compile.

xcross parses a subset of Ruby syntax rather than executing Ruby. For computed build inputs, provide a resolved `<name>.podspec.json` alongside the podspec. Script phases and `prepare_command` are not supported, even in JSON. If the plugin requires these steps, look for a release with a native SwiftPM manifest.

### AppDelegate and SceneDelegate

By default xcross compiles the project's Runner target, including `AppDelegate.swift` and `SceneDelegate.swift` when present. Keep the Flutter plugin registration call in the project. xcross supplies a registrant for both SwiftPM and CocoaPods plugins in place of `GeneratedPluginRegistrant.m`.

iOS 27 does not launch apps built with its SDK unless they use the UIScene lifecycle. `flutter build ios` migrates projects whose `AppDelegate` still matches Flutter's template by rewriting `AppDelegate` and `Info.plist`. xcross gives the app the same migration, but only for the build: your files stay as they are. If the project differs from the template, xcross warns and you migrate it by following [Flutter's guide](https://flutter.dev/to/uiscene-migration). To turn this off, set `enable-uiscene-migration: false` under `flutter: config:` in `pubspec.yaml`.

If you set `XCROSS_RUNNER=shim`, the generic Objective-C runner replaces those sources. In that mode, initialize native SDKs in a plugin or from Dart.

### Other limits

- Only arm64 iOS device slices of binary frameworks are used.
- Changing the Swift toolchain invalidates the Darwin SDK and plugin builds. Re-run `xcross sdk install`, then `xcross flutter clean`. See [Darwin SDK](darwin-sdk.md).
- Native plugin code is not hot reloaded. Rebuild with `xcross flutter run`.

## Troubleshooting

<details>
<summary>Black screen, or a plugin call never returns</summary>

Check for a warning that a plugin declares native iOS code but has no manifest or podspec. Verify the package version and the platform directory (`darwin/` for `sharedDarwinSource: true`, otherwise `ios/`).

Run with `-v` and read the `[Runner]` plugin registration lines in the device log.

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
package | flutter build | How Runner is built. | flutter-build.md
```
