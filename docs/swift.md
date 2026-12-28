---
title: Swift and Xcode apps
description: Build, sign, install and run native Xcode (.xcodeproj / .xcworkspace) and SwiftPM (Package.swift) iOS apps from Windows, Linux or macOS.
label: Swift & Xcode
---

`xcross swift` builds, signs, installs and runs native iOS apps written in Swift, Objective-C, C and C++ from **Windows**, **Linux** or **macOS**. It supports Xcode projects (`.xcodeproj` and `.xcworkspace` with a scheme) and SwiftPM projects (`Package.swift`, with optional configuration in `xcross_project.yaml`). On Windows and Linux you can build without running Xcode.

```flow
code | Xcode or SwiftPM | `.xcodeproj`, `.xcworkspace`, `Package.swift`
cpu | Native toolchain | `swiftc`, `clang`, `ld64.lld`, `llvm-ar`
archive | Pure-Dart resources | `.xcassets`, `.xcstrings`, `.xib`, `Info.plist`
lock | Sign + install | Apple ID or API key
smartphone | Launch + watch | CoreDevice on iOS 17+, `r` to rebuild
```

```cards
archive | Zero config for Xcode | Existing `.xcodeproj` and `.xcworkspace` apps build directly from `project.pbxproj`, `.xcscheme` and `.xcconfig`. | #native-xcode-projects
package | SwiftPM apps | Create new apps with `xcross swift new` or build library and executable SwiftPM packages. | #swiftpm-apps
layers | Simulator anywhere | Build `arm64` iOS Simulator `.app` bundles natively on Windows, Linux and macOS. | #simulator-builds
refresh | Fast restart loop | `xcross swift run --watch` hashes sources and rebuilds, reinstalls and relaunches on `r`. | #watch-mode
```

## Host setup

Unlike Compose Multiplatform, `xcross swift` does not depend on Kotlin/Native, so every host OS and architecture works — including **Windows ARM64** and **Linux aarch64**.

```matrix
Host | Device builds (`.app` / `.ipa`) | Simulator builds (`.app`) | Run on physical iPhone (iOS 17+)
Windows x64 / ARM64 | yes | yes (build-only) | yes
Linux x64 / aarch64 | yes | yes (build-only) | yes
macOS arm64 / x64 | yes | yes (install and run on compatible arm64 simulators) | yes
```

```steps
Install Swift | | On Linux install Swift 6.4 or newer with [swiftly](https://www.swift.org/install/linux/). On Windows `xcross setup` installs Swift for you. On macOS install Xcode and [check the selected iOS SDK](swiftpm.md#set-up-the-ios-sdk).
Install LLVM + pymobiledevice3 | xcross setup | Installs stock `clang` 20+, `ld64.lld` 19+, `llvm-ar` and `pymobiledevice3` (Windows also gets VS Build Tools and Python).
Extract the Darwin SDK (once) | xcross sdk install ~/Downloads/Xcode.xip | Extracts and patches the iOS SDK against your active Swift toolchain. See [Darwin SDK](darwin-sdk.md).
Sign in (once) | xcross auth --apple-id you@example.com | Free Apple IDs work; paid teams can use an App Store Connect API key. See [Authentication](authentication.md).
Check readiness | xcross swift doctor | Read-only check of project discovery, Swift imports, toolchain, SDK and devices.
```

> [!IMPORTANT]
> Run `xcross sdk install <Xcode.xip>` again whenever you switch Swift toolchains (`swiftly use`, distro upgrade). See [Requirements](requirements.md).

### What `xcross swift doctor` checks

Run `xcross swift doctor` from your project root before a build:

| Section           | Checks                                                                                                                      |
| ----------------- | --------------------------------------------------------------------------------------------------------------------------- |
| `Swift project`   | Discovers `.xcworkspace`, `.xcodeproj` or `Package.swift`, reports scheme/product, deployment target, `xcross_project.yaml` `swift:` settings, unsupported Xcode resources/scripts, and checks Swift imports against the Darwin SDK |
| `Swift toolchain` | Host OS support, `swift`, `clang++`, `llvm-ar`, Swift minimum version, `iOS clang`, `ld64.lld`, PATH shadows, and Darwin SDK |
| `Deployment`      | `pymobiledevice3`, Apple ID or App Store Connect credentials, and connected devices (iOS 17+)                                 |

For CI or simulator work, use `xcross swift doctor --build-only` to check the project and toolchain without probing physical devices or signing credentials.

## Create a project with `swift new`

`xcross swift new <name>` scaffolds a ready-to-build SwiftUI iOS project:

```sh tab="Library app (default)"
xcross swift new MyApp --org-id com.example
cd MyApp
xcross swift doctor
xcross swift run
```

```sh tab="Executable product"
xcross swift new MyApp --bundle-id com.acme.myapp --executable
```

```text
MyApp/
  Package.swift                  # swift-tools-version: 6.0, .iOS(.v17), .library or .executable
  xcross_project.yaml            # swift: section with org_id/bundle_id, product: MyApp
  .gitignore                     # .build/, build/, .xcross/, .DS_Store
  .sourcekit-lsp/config.json     # {"swiftPM": {"swiftSDK": "arm64-apple-ios"}}
  Sources/
    MyApp/
      MyAppApp.swift             # @main SwiftUI App
      ContentView.swift
```

| Flag                | Default       |                                                                                                      |
| ------------------- | ------------- | ---------------------------------------------------------------------------------------------------- |
| `--org-id <id>`     | `com.example` | Reverse-DNS organization prefix (`bundle_id` becomes `<org_id>.<module>`)                            |
| `--bundle-id <id>`  |               | Explicit `swift.bundle_id` written to `xcross_project.yaml` instead of `swift.org_id`                |
| `--executable`      | off           | Declare an `.executable` product and `.executableTarget` instead of `.library` + `.target`           |
| `--skip-lsp`        | off           | Omit `.sourcekit-lsp/config.json` and write `swift.skip_lsp: true` in `xcross_project.yaml`          |
| `--force`           | off           | Overwrite existing files in a non-empty target directory                                             |
| `--directory <dir>` | current dir   | Parent directory where `<name>` is created                                                           |

Project names must match `^[a-zA-Z_][a-zA-Z0-9_-]*$`. Hyphens are converted to underscores for the Swift module identifier (`my-app` becomes module `my_app`).

> [!NOTE]
> `xcross sdk install` stores the Darwin Swift SDK bundle (`xcross-darwin.artifactbundle`) at `<configRoot>/xcross/swift-sdks` (`~/.config/xcross/swift-sdks` on Linux/macOS, `%APPDATA%\xcross\swift-sdks` on Windows) rather than SwiftPM's default `~/.swiftpm/swift-sdks`. To let SourceKit-LSP resolve `"arm64-apple-ios"`, set `swiftPM.swiftSDKsDirectory` to that `swift-sdks` directory in your SourceKit-LSP configuration or register the bundle with `swift sdk install`.

## Project detection

`xcross swift` resolves the project container in the following precedence order:

```steps
`--project <path>` | CLI override | Accepts `.xcworkspace`, `.xcodeproj`, `Package.swift`, `Package@swift-*.swift`, or a folder containing `Package.swift`.
`swift.project` in `xcross_project.yaml` | Project config | Relative to the project root (or absolute).
Single `*.xcworkspace` | Auto-discovered | Errors if multiple `.xcworkspace` directories exist in the root.
Single `*.xcodeproj` | Auto-discovered | Errors if multiple `.xcodeproj` directories exist in the root.
`Package.swift` | Auto-discovered | Falls back to the highest-versioned `Package@swift-*.swift` when `Package.swift` is absent.
```

- **Schemes (`--scheme` or `swift.scheme` in `xcross_project.yaml`)**: selects a matching `.xcscheme` across `xcshareddata/xcschemes/` (shared schemes win) and `xcuserdata/*.xcuserdatad/xcschemes/`. Passing `--scheme` or setting `swift.scheme` on a SwiftPM project fails fast because SwiftPM packages do not have schemes.
- **Products / targets (`--product` or `swift.product` in `xcross_project.yaml`)**: selects a specific SwiftPM product (or Xcode target by `productName` or `name`).

## Native Xcode projects

Existing Xcode apps and workspaces build directly without needing `xcross_project.yaml`. `xcross` parses `contents.xcworkspacedata`, `project.pbxproj`, `.xcscheme`, `.xcconfig` and `Info.plist` in pure Dart.

```sh tab="Single project"
xcross swift build
xcross swift build --configuration release --ipa
```

```sh tab="Workspace + scheme"
xcross swift build --project MyApp.xcworkspace --scheme MyAppProd --configuration release --ipa --sign -u <UDID>
```

### Multi-target graphs

`XcodeProjectBuilder` resolves cross-project and intra-project dependencies topologically before compiling the root application target:

```flow vertical
settings | Scheme + root target | `LaunchAction` runnable or `BuildAction` app target (or `--product`)
layers | Cross-project graph | `PBXTargetDependency`, `PBXContainerItemProxy`, `PBXReferenceProxy`, `Frameworks`, `Copy Files`
cpu | Dependency products | Static `.a` (`llvm-ar`), dynamic `.dylib` / `.framework`, `.xcframework` slices, SwiftPM packages (static products linked in, dynamic ones embedded as frameworks)
archive | Bundles + plugins | `.bundle` resource bundles and `.appex` app extensions in `PlugIns/`
smartphone | Root `.app` | Main executable, `Frameworks/`, `PlugIns/`, `Assets.car`, `Info.plist`, `PkgInfo`
```

| Xcode construct                            | How xcross handles it                                                                                                                  |
| ------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------- |
| `.xcworkspace`                             | Parses `<FileRef>` (`group:`, `container:`, `self:`, `absolute:`) and `<Group>`; loads every referenced `.xcodeproj`                    |
| `.xcscheme`                                | Uses `<LaunchAction>` configuration for `debug` and `<ArchiveAction>` configuration for `release`, plus `<BuildAction>` dependencies   |
| Static libraries & static frameworks       | Built with `llvm-ar`, propagating transitive static libraries, system libraries, frameworks and weak frameworks to consumers           |
| Dynamic frameworks & `.dylib` targets      | Linked with `@rpath` install names, embedded into `Frameworks/`, stripped of `Headers/`, `PrivateHeaders/` and `Modules/`               |
| `.xcframework` dependencies                | `XcframeworkResolver` picks the matching `arm64` slice (`ios` vs `ios` + `simulator`), probes `MH_DYLIB` vs static `ar`, and embeds dynamic slices |
| SwiftPM packages in Xcode                  | Collects `XCRemoteSwiftPackageReference` and `XCLocalSwiftPackageReference` products and links static ones into each app, extension, or framework that uses them, as Xcode does. Dynamic products are embedded as frameworks. When a dynamic framework and another target both use packages, they share one `AppPackageDependencies.framework`. Built by the shared [SwiftPM engine](swiftpm.md) |
| Xcode 16 synchronized folders              | Walks `PBXFileSystemSynchronizedRootGroup` folders and honors per-target `membershipExceptions`                                       |
| App extensions (`.appex`)                  | Compiled with `-application_extension` and entry point `_NSExtensionMain`, embedded in `PlugIns/`, given their own bundle ID and back-deploy dylibs |
| Layered `.xcconfig` & build settings       | Evaluates project `.xcconfig` → project settings → target `.xcconfig` → target settings → CLI overrides (`--bundle-id`, `--app-name`) |
| Conditional build settings                 | Evaluates `[sdk=...]`, `[config=...]`, `[arch=...]`, `$(inherited)`, recursive `$(VAR)` / `${VAR}`, and modifiers (`:rfc1034identifier`, `:c99extidentifier`, `:lower`, `:upper`, etc.) |

If a `swift:` section is present in `xcross_project.yaml` alongside an `.xcodeproj` or `.xcworkspace`, its `product`, `scheme`, `bundle_id`/`org_id`, `info_path`, `entitlements_path`, `icon_path` and `resources` act as overrides over the Xcode project's defaults.

## Mixed Swift, Objective-C, and C++

Targets can freely mix `.swift`, `.m`, `.mm`, `.c`, `.cpp`, `.cc` and `.cxx` files:

- **Bridging headers**: `SWIFT_OBJC_BRIDGING_HEADER` is passed to `swiftc` via `-import-objc-header`.
- **Swift-to-ObjC headers**: When a target contains Objective-C/C++ sources or builds a framework/library, `NativeTargetCompiler` emits `<Module>-Swift.h` (`-emit-objc-header`) and `<Module>.swiftmodule` (`-emit-module`), placing them on search paths for C/ObjC compilation and downstream targets.
- **Framework module maps**: Public and private headers in `PBXHeadersBuildPhase` are staged into the `.framework`, honoring `MODULEMAP_FILE` or synthesizing `module.modulemap` (and passing `-import-underlying-module` to Swift when appropriate).
- **Flags & ARC**: Honors `CLANG_ENABLE_OBJC_ARC`, `CLANG_ENABLE_MODULES`, `GCC_C_LANGUAGE_STANDARD`, `CLANG_CXX_LANGUAGE_STANDARD`, `GCC_PREPROCESSOR_DEFINITIONS`, `SWIFT_ACTIVE_COMPILATION_CONDITIONS`, `HEADER_SEARCH_PATHS` / `USER_HEADER_SEARCH_PATHS` / `FRAMEWORK_SEARCH_PATHS` / `SWIFT_INCLUDE_PATHS` / `LIBRARY_SEARCH_PATHS` (including recursive `/**`), `OTHER_CFLAGS`, `OTHER_CPLUSPLUSFLAGS`, `OTHER_SWIFT_FLAGS`, and `OTHER_LDFLAGS` (translating `-Wl,...` and `-weak_framework` for Swift-driver links). Targets with Swift or ObjC link with `-Xlinker -ObjC`.
- **Swift macros**: Compiles with the [Open Apple Macros](swift-macros.md) server (`SwiftUIMacros`, `PreviewsMacros`, `FoundationModelsMacros`) on Linux and Windows, plus Apple SDK plugins when running on macOS.
- **Windows long command lines**: On Windows, `WindowsCommandLineSpiller` automatically spills tool invocations reaching 28,000+ UTF-16 code units into content-addressed `@file` response files (with GNU quoting for `clang`/`clang++`/`ld64.lld` and Windows quoting for `swiftc`) so large projects never hit the 32,767-character `CreateProcessW` limit.

## SwiftPM apps

`xcross swift` builds both standalone `Package.swift` packages and SwiftPM apps configured via the `swift:` section in `xcross_project.yaml`:

```matrix
Package product | How xcross builds it | Mutates source dir
`.library` (default) | Generates an executable wrapper in the SwiftPM cache workspace (`workspace.packages`) and builds with `swift build` | never
`.executable` (`--executable`) | Builds the `.executable` product directly with `swift build` in `debug` or `release` | never
```

### `xcross_project.yaml` (`swift:` section)

The `swift:` section inside `xcross_project.yaml` is optional for SwiftPM and Xcode projects. When present, unknown keys under `swift:` are rejected so typos fail fast:

```yaml
swift:
  org_id: com.acme                 # or bundle_id: com.acme.MyApp
  product: MyApp                   # SwiftPM product or Xcode target/product name
  # project: App.xcworkspace       # optional explicit container path
  # scheme: MyApp                  # Xcode projects/workspaces only
  # info_path: App/Info.plist
  # entitlements_path: App/App.entitlements
  # icon_path: Assets/Icon.png     # must end in .png
  # resources:
  #   - Assets/ExtraData
  # skip_lsp: false
  # extensions:
  #   - product: MyWidget
  #     info_path: Sources/MyWidget/Info.plist
  #     entitlements_path: Sources/MyWidget/MyWidget.entitlements
  #     resources:
  #       - Assets/WidgetData
```

- **App extensions in SwiftPM**: Entries under `swift.extensions:` compile from `Sources/<target>` (or the target's `path` in `Package.swift`), link against the main executable's Swift modules/dylibs/frameworks, compile any declared target resources, embed as `PlugIns/<product>.appex`, and default their bundle ID to `<appBundleId>.<product>` unless `bundle_id:` is set.
- **Bundle ID fallback**: `--bundle-id` → `xcross_project.yaml` (`swift.bundle_id` or `<swift.org_id>.<product>`) → `project.pbxproj` (Xcode projects) → `com.example.<sanitized>`.

> [!NOTE]
> `swift:` settings live under `swift:` inside `xcross_project.yaml`, separate from the top-level `bundle_id: original|prefixed` registration choice. See [Configuration](configuration.md#swift-projects).

## Pure-Dart resources and `Info.plist`

xcross compiles app resources in pure Dart without `actool`, `ibtool` or `xcstringstool`:

| Resource / metadata    | Output in `.app`                                                                                                  | Notes                                                                                |
| ---------------------- | ----------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------ |
| `.xcassets`            | `Assets.car` + loose `AppIcon*.png` + `CFBundleIcons`                                                             | Image, color and app icon sets (PNG, JPEG, GIF, WebP, HEIC/HEIF/AVIF, SVG, PDF). See [App resources](app-resources.md) |
| `.xcstrings`           | `<lang>.lproj/<Table>.strings` and `<lang>.lproj/<Table>.stringsdict`                                             | Translates string units, plurals and multi-arg substitutions; device variations warn and skip |
| `.xib`                 | `<Name>.nib` (preserving `<lang>.lproj/` when inside one)                                                         | Compiles iOS Auto Layout `.xib` documents (`view`, `label`, `button`, `imageView`, `stackView`) |
| `LaunchScreen.storyboard` | `Base.lproj/<Name>.storyboardc` or synthesized `UILaunchScreen`                                                | Simple launch screens compile; complex ones fall back to `UILaunchScreen` + warning  |
| Nested SwiftPM bundles | `<Package>_<Target>.bundle` with compiled `.xcassets`, `.xcstrings` and `.xib`                                    | Compiled automatically inside SwiftPM resource bundles before embedding              |
| `Info.plist` + `PkgInfo` | Binary `Info.plist` + `PkgInfo`                                                                                 | Merges `INFOPLIST_KEY_*` settings, `DT*` SDK metadata, `UIDeviceFamily` and expanded `$(VAR)` values |
| Swift runtime dylibs   | `Frameworks/libswift*.dylib`                                                                                      | Back-deployment dylibs (e.g. `libswiftCompatibilitySpan.dylib`) thinned to app slices |

## Build, install, and run

```sh tab="Build unsigned .app"
xcross swift build
```

```sh tab="Signed release .ipa"
xcross swift build --configuration release --ipa --sign -u <UDID>
```

```sh tab="Install without debugger"
xcross swift install                 # release by default
xcross swift install --app build/xcross-ios/MyApp.app
```

```sh tab="Run on device"
xcross tunnel                        # in another elevated terminal, once per reconnect
xcross swift run                     # debug by default, or --configuration release
```

```text
build/xcross-ios/
  <App>.app                         # --target-platform iphone (default)
  <App>.ipa                         # when --ipa is passed
  intermediates/                    # per-target objects, modules, car-cache, rsp files
build/xcross-ios/simulator/
  <App>.app                         # --target-platform simulator (ad-hoc signed)
  intermediates/
```

On your first device build or run, xcross asks whether to register the **original** bundle ID or an `XCR-` prefixed one and saves that choice in `xcross_project.yaml`. See [Bundle identity](bundle-identity.md) and [CLI reference](cli.md#swift).

Run `xcross swift clean` to delete `build/xcross-ios` (including `simulator` and `intermediates`) and `build/xcross-ios-simulator` for the current project without touching shared SwiftPM caches or the Darwin SDK.

## Watch mode

`xcross swift run --watch` keeps the CoreDevice session and `xcross tunnel` warm and runs an edit-rebuild-reinstall-relaunch loop:

```keys
r | Rebuild if watched files changed, then re-sign, reinstall and relaunch
q | Quit the watch session
```

- **Content-hash detection**: `SwiftSourceWatcher` hashes watched files (FNV-1a), so editor saves without content changes or mtime jitter on Windows/WSL/shared mounts do not trigger unnecessary rebuilds.
- **Safe failure recovery**: If a rebuild fails, xcross prints `Rebuild failed: ...`, keeps the previous build running on the phone, and marks the changed files dirty so the next `r` rebuilds once you fix the error.
- **Watched files**: `Package.swift`, `Package.resolved`, `xcross_project.yaml`, `project.pbxproj`, `contents.xcworkspacedata`, plus `.swift`, `.m`, `.mm`, `.c`, `.cpp`/`.cc`/`.cxx`, `.h`/`.hh`/`.hpp`/`.hxx`, `.pch`, `.modulemap`, `.xcconfig`, `.xcscheme`, `.plist`, `.entitlements`, `.storyboard`, `.xib`, `.xcstrings`, `.strings`, `.stringsdict`, `.json`, `.png`, `.ttf` and `.otf`.
- **Skipped directories**: `.build`, `.dart_tool`, `.git`, `.swiftpm`, `DerivedData`, `build`, `xcuserdata`.

## Simulator builds

Unlike Compose Multiplatform (whose Kotlin/Native simulator target is macOS-only), `xcross swift build --target-platform simulator` runs natively on **Windows**, **Linux** and **macOS**:

```sh
xcross swift build --target-platform simulator
xcross swift build --target-platform simulator --configuration release
```

- Compiles and links for `arm64-apple-ios-simulator` (`iphonesimulator` SDK conditions and simulator `.xcframework` slices).
- Embeds empty framework stubs for static frameworks (`embedsEmptyFrameworkStubs`) and ad-hoc signs every Mach-O binary (`App`, `.appex`, `.framework`, `.dylib`) in-process.
- Writes `build/xcross-ios/simulator/<App>.app`.

On macOS, boot an iOS simulator first and set `UDID` to its UUID from `xcrun simctl list devices booted`. Use the UUID, not a simulator name or the alias `booted`.

```bash
xcross swift install --target-platform simulator --udid "$UDID" --app build/xcross-ios/simulator/MyApp.app
xcross swift run --target-platform simulator --udid "$UDID" --app-argument=--demo
```

`install --app` installs the existing simulator bundle without rebuilding or launching it. Omit `--app` to build first (release by default). `run` builds with xcross (debug by default), installs and launches via `simctl`, then returns without attaching a debugger or waiting for the app to exit. Repeat `--app-argument` to pass more arguments.

Neither command signs for a device or contacts physical devices in simulator mode. `--device-id`, `--usb`, `--wifi`, `--device-connection` and `--watch` are not supported in this mode.

> [!NOTE]
> Simulator builds are **build-only** off macOS (`xcross` does not run an iOS Simulator on Windows or Linux). `--ipa` and `--sign` are rejected for `--target-platform simulator`.

## Limits and workarounds

| Xcode feature / file type                               | Status off Xcode                 | Actionable workaround                                                                                   |
| ------------------------------------------------------- | -------------------------------- | ------------------------------------------------------------------------------------------------------- |
| `.metal` shaders                                        | Skipped with warning             | Precompile to `.metallib` on macOS and include it as a resource, or gate Metal shader loading           |
| `.xcdatamodeld`, `.xcdatamodel`, `.xcmappingmodel`      | Skipped with warning (`momc`)    | Define models programmatically (`NSManagedObjectModel`), use SQLite/GRDB, or bundle precompiled `.momd` |
| `.mlmodel`, `.mlpackage`                                | Skipped with warning (`coremlc`) | Compile to `.mlmodelc` on macOS and add the `.mlmodelc` folder as a bundle resource                     |
| `PBXShellScriptBuildPhase` (Run Script phases)          | Not executed (warns)             | Run code-generation scripts (SwiftGen, Sourcery, etc.) beforehand or commit generated sources           |
| Non-launch `.storyboard` UI files                       | Skipped with warning (`ibtool`)  | Build UI in SwiftUI or programmatic UIKit, use supported `.xib` files, or ship precompiled `.storyboardc` |
| Complex `.xib` tags/attributes                          | Skipped with warning             | Stick to Auto Layout `view`, `label`, `button`, `imageView`, `stackView` or build UI in Swift           |
| Unit & UI test targets (`unitTest`, `uiTest`)           | Skipped from app build graph     | Build and test platform-independent SwiftPM logic with `swift test` on host                             |
| CocoaPods dependencies                                  | Static linking from `Pods.xcodeproj` | Put `Podfile` at the Xcode project or workspace root and [install CocoaPods](requirements.md#cocoapods)       |
| SwiftData / AppIntents / TipKit macros on Linux/Windows | Require macOS SDK plugins        | Build targets using `@Model` or `@AppIntent` on macOS, or use OpenAppleMacros-supported modules (`SwiftUI`, `#Preview`, `FoundationModels`). See [Swift macros](swift-macros.md) |
| Unsupported `.xcassets` sets & device-specific `.xcstrings` | Skipped with warning         | Use image, color and app icon sets in `.xcassets`; avoid device-specific `.xcstrings` variations        |

## Troubleshooting

<details>
<summary>Multiple .xcworkspace or .xcodeproj directories found</summary>

Pass the container explicitly or pin it in `xcross_project.yaml`:

```sh
xcross swift build --project MyApp.xcworkspace
```

```yaml
# xcross_project.yaml
swift:
  project: MyApp.xcworkspace
```

</details>

<details>
<summary>Schemes are not supported for SwiftPM projects</summary>

`Package.swift` projects use products (`--product`), not Xcode schemes (`--scheme`). Remove `--scheme` (or `swift.scheme` from `xcross_project.yaml`), or pass `--project path/to/App.xcodeproj`.

</details>

<details>
<summary>Signing fails or registers an XCR- prefixed App ID unexpectedly</summary>

`xcross` saves the first-run App ID decision (`original` or `prefixed`) under top-level `bundle_id` in `xcross_project.yaml`, separate from `swift.bundle_id`. Set `bundle_id: original` in `xcross_project.yaml` or run once with `XCROSS_BUNDLE_ID=original` when using Sign in with Apple, push notifications or App Groups. See [Bundle identity](bundle-identity.md).

</details>

<details>
<summary>Xcode build prints warnings about skipped .metal, .xcdatamodeld, or Run Script phases</summary>

Those build steps rely on Xcode-only macOS tools (`metal`, `momc`, `coremlc`, `ibtool`) or arbitrary shell script phases. See [Limits and workarounds](#limits-and-workarounds) for how to precompile assets or replace script phases.

</details>

## Related

```cards
code | CLI reference | Every `xcross swift` subcommand and flag. | cli.md#swift
settings | Configuration | `xcross_project.yaml` and `swift:` settings. | configuration.md#swift-projects
package | SwiftPM | How xcross resolves and builds Swift packages. | swiftpm.md
layers | App resources | Pure-Dart `Assets.car`, launch screens and `.xib` compilation. | app-resources.md
code | Swift macros | `SwiftUIMacros`, `#Preview` and `FoundationModelsMacros`. | swift-macros.md
smartphone | Devices | Selecting a device, `xcross tunnel` and iOS 17+. | devices.md
```
