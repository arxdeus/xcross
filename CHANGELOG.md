## 2.4.3

- Flutter projects that still match Flutter's older template are built with the UIScene lifecycle, which iOS 27 requires, as `flutter build ios` does. The project files are not changed. Customized projects get a warning with a link to Flutter's migration guide. Set `enable-uiscene-migration: false` in `pubspec.yaml` to turn it off. ([#347](https://github.com/arxdeus/xcross/pull/347))
- Flutter apps using Firestore through CocoaPods, and other apps that depend on `BoringSSL-GRPC`, now build on Windows and Linux. Pods whose `.mm` files use `@import` must set `-fcxx-modules`, as in Xcode. ([#352](https://github.com/arxdeus/xcross/pull/352))
- Release apps no longer contain xcross names in generated classes, frameworks and `Assets.car`, or toolchain and cache paths from the build machine. Swift and Compose Release builds write dSYMs beside the `.app` and strip local paths from the binaries. ([#346](https://github.com/arxdeus/xcross/pull/346), [#348](https://github.com/arxdeus/xcross/pull/348), [#349](https://github.com/arxdeus/xcross/pull/349))
- App icons and launch storyboards are compiled more closely to Xcode's output, and static Swift packages are linked into each app or extension instead of an embedded framework where possible. ([#346](https://github.com/arxdeus/xcross/pull/346))

## 2.4.2

- `xcross auth` signs in again after Apple began rejecting correct passwords with `-20970` ("Your account information was entered incorrectly") and device identities with `-29004`. An identity saved by an older version is replaced the next time you run `xcross auth`. ([#344](https://github.com/arxdeus/xcross/pull/344))
- Signing falls back to the cached provisioning profile when the anisette server answers with a 5xx error. The warning now names the anisette server as the cause and suggests changing it with `XCROSS_ANISETTE_URL`. ([#337](https://github.com/arxdeus/xcross/pull/337))
- Widgets and other app extensions with a Swift `@main` no longer crash at launch. They start at `NSExtensionMain`, as in Xcode. ([#329](https://github.com/arxdeus/xcross/pull/329))
- Flutter apps using `sentry_flutter` no longer crash with an unrecognized selector when built on Windows. SwiftPM packages there now link their released binary frameworks instead of experimental source builds, and extracting them does not need Developer Mode. ([#341](https://github.com/arxdeus/xcross/pull/341))
- Flutter plugins and SwiftPM packages with asset catalogs now build on Windows and Linux instead of failing on a missing `actool`. ([#340](https://github.com/arxdeus/xcross/pull/340))
- Compose debug builds with Kotlin 2.5.0 no longer fail with `cache not applied` while building dependency caches. ([#336](https://github.com/arxdeus/xcross/pull/336))

## 2.4.1

- Flutter plugins with a Dart implementation, such as `shared_preferences`, keep working after a hot restart in `xcross flutter run` instead of failing with `MissingPluginException`. ([#327](https://github.com/arxdeus/xcross/pull/327))
- `xcross flutter run` stays attached to the app when stdin is `/dev/null`. ([#324](https://github.com/arxdeus/xcross/pull/324))
- Compose apps whose Swift code imports SwiftPM packages with Clang headers, such as GoogleSignIn, no longer fail with missing header errors. ([#325](https://github.com/arxdeus/xcross/pull/325))
- On Windows, `xcross dn doctor` and `xcross dn build` accept DartNative iOS engines that `dn precache` extracted with lowercased file names. DartNative builds on Windows ARM64 also work with the SDK's x64 Dart, and pods such as FlexLayout that expose C++ headers now compile. ([#326](https://github.com/arxdeus/xcross/pull/326))
- Duplicate symbols in code removed by dead stripping no longer fail the link, for example when a package and a static XCFramework include the same C++ library. Duplicates that remain in use still fail. ([#328](https://github.com/arxdeus/xcross/pull/328))

## 2.4.0

- SwiftPM now uses Swift Build by default for iOS packages in Swift, Flutter and Compose projects on Linux, Windows and macOS. Select the old backend with `--swift-backend native-legacy` or set `swift_backend: native-legacy` in `xcross_project.yaml`. The `.yml` spelling is also supported. ([#311](https://github.com/arxdeus/xcross/pull/311))
- On macOS, `xcross swift install` and `xcross swift run` can target a booted iOS Simulator with `--target-platform simulator --udid <uuid>`. Use `xcross swift doctor --build-only` to check the project and toolchain without probing devices or signing credentials. ([#319](https://github.com/arxdeus/xcross/pull/319))
- ExtensionKit app extensions, such as Device Activity reports, are embedded in `Extensions/` and are included in signing and bundle inspection. ([#305](https://github.com/arxdeus/xcross/pull/305), [#319](https://github.com/arxdeus/xcross/pull/319))
- Flutter debug builds use Dart JIT on physical arm64 devices running iOS 26 or later. ([#314](https://github.com/arxdeus/xcross/pull/314))
- Native Swift builds honor Xcode's Swift concurrency and C++ interoperability settings and resolve the `<swift/bridging>` header and local Swift packages with absolute paths. ([#303](https://github.com/arxdeus/xcross/pull/303), [#304](https://github.com/arxdeus/xcross/pull/304), [#302](https://github.com/arxdeus/xcross/pull/302))
- The string catalog compiler accepts `.xcstrings` files with any 1.x format version. ([#300](https://github.com/arxdeus/xcross/pull/300))
- Apple ID sign-in recovers when the anisette server rejects saved provisioning data and fixes a server error that could prevent sign-in from starting. ([#322](https://github.com/arxdeus/xcross/pull/322), [#323](https://github.com/arxdeus/xcross/pull/323))

## 2.3.2

- Build, install and run DartNative iOS apps with `xcross dn build`, `xcross dn install` and `xcross dn run`. Debug sessions support hot reload. ([#295](https://github.com/arxdeus/xcross/pull/295))
- Flutter iOS builds now expand `Info.plist` variables using inline Xcode project and target settings, including flavor-specific overrides. The storyboard compiler also supports modern Flutter `Main.storyboard` files with Interface Builder metadata and opaque white sRGB backgrounds. ([#291](https://github.com/arxdeus/xcross/pull/291))
- CocoaPods builds now handle Swift 5.x language versions and nested public headers. ([#289](https://github.com/arxdeus/xcross/pull/289))
- Compose builds read the Kotlin version from a root `libs.versions.toml` and honor the Xcode project's active iOS deployment target even without Swift packages. ([#290](https://github.com/arxdeus/xcross/pull/290))
- `xcross flutter doctor` validates the Flutter SDK and checks the LLVM tools selected for the build. ([#288](https://github.com/arxdeus/xcross/pull/288))
- `xcross sdk install` now warns about Apple's hardware restrictions on SDK use. ([#294](https://github.com/arxdeus/xcross/pull/294))
- On Windows, `xcross setup --manager direct` now falls back to a recent stable LLVM release if the latest one lacks an installer for your CPU. Explicit version and SHA-256 pins still take precedence.

## 2.3.1

- Fix a Swift 6.4 compiler crash on Windows when building Flutter iOS release apps with SwiftPM plugins such as Sentry. ([#287](https://github.com/arxdeus/xcross/pull/287))
- Build iOS apps that use CocoaPods on Windows and Linux. Flutter, Swift and Compose projects with a `Podfile` now run `pod install` and compile the selected Pods. Without a `Podfile`, Flutter can build supported podspec-only plugins without Ruby. ([#286](https://github.com/arxdeus/xcross/pull/286))
- Flutter iOS builds compile the project's own Runner sources and storyboards, including a custom Swift app delegate, and link SwiftPM plugins statically where possible. Release builds better match Xcode's bundle layout, debug symbols and framework signing. ([#284](https://github.com/arxdeus/xcross/pull/284))
- The iOS asset catalog compiler now uses icon atlases and LZFSE v2 compression, with rendition metadata and bundle metadata that more closely match Xcode. Rebuilds invalidate catalogs produced by the previous encoder. ([#283](https://github.com/arxdeus/xcross/pull/283))
- Layered launch storyboards with two image views keep both the background and foreground images, including layouts with reversed constraint references. ([#282](https://github.com/arxdeus/xcross/pull/282))

## 2.3.0

- Build, sign, install and run native SwiftPM and Xcode iOS apps on Windows and Linux with `xcross swift`. Start a SwiftUI app with `xcross swift new MyApp` or build an existing project with `xcross swift build`.
- Use `xcross inspect` to check a bundle's signing, entitlements and binaries, inspect project settings, list connected devices, stream device logs and retrieve crash reports.
- `xcross upload` shows confirmed upload progress, transfer speed and elapsed time. It displays App Store Connect processing separately, wraps warnings and prints the TestFlight link on its own line.
- Fix App Store Connect error 90125 for generated iOS static framework stubs, including Sentry, by emitting the encryption information expected for an empty device binary.
- **Breaking for fastlane:** Replace `xcross_build` with `xcross_flutter_build` or `xcross_compose_build` and remove the `framework` option. Use `xcross_swift_build` for native Swift projects.
- Windows setup now checks that the linker can target iOS. Device names are decoded as UTF-8, and `xcross tunnel` distinguishes disabled Developer Mode from a USB disconnect.
- Compose apps preserve their `CFBundleDisplayName` and `UILaunchScreen` settings. Flutter builds summarize bundle warnings and give clearer diagnostics for Windows paths with spaces.
- Flutter builds now run asset transformers declared by the app and its dependencies. Transformer chains apply to individual files, directory entries and resolution variants. Shader transformers run before `impellerc`.
- If Maven Central rate-limits a Kotlin/Native download (HTTP 429), `xcross compose` now tries the same archive from JetBrains' official GitHub release.
- On Windows and Linux, `xcross compose setup` now downloads the iOS libraries directly from the Apple Silicon archive for every Kotlin version, including 2.5.0. Run setup again to refresh caches built with the Intel Mac archive. ([#275](https://github.com/arxdeus/xcross/issues/275))
- Add `xcross compose install` to build (default: `--configuration release`), sign, and install a persistent Compose Multiplatform iOS app onto a connected device without launching a CoreDevice debugger session or requiring `xcross tunnel` over USB. Accepts `--configuration debug` or `--app <path.app>` to sign and install a prebuilt bundle.
- Image sets and app icons in `Assets.xcassets` can use SVG, PDF, HEIC, HEIF and AVIF files. The native asset catalog compiler decodes them in pure Dart on any host. SVG and the first page of a PDF are rasterized at 1x, 2x and 3x from their point size, like `actool` does for a single-scale vector slot, and the document is stored too. PDF text with embedded fonts is drawn. Features xcross cannot draw, such as SVG `<text>`, animation or PDF text in fonts that are not embedded, are left out with one warning per file and feature. HEIC and AVIF are decoded instead of being left out of `Assets.car`. `actool` itself silently drops AVIF images. PNG, JPEG and HEIC images with an embedded ICC profile, such as Display P3 iPhone photos, Adobe RGB or gray, are converted to sRGB the way `actool` does instead of showing washed-out or oversaturated colors. Corrupt, oversized (more than 16384 px on a side or 64 megapixels) or malicious files only drop themselves with a warning. The decoders live in the new `image_codec` package, which any Dart program can use. ([#218](https://github.com/arxdeus/xcross/issues/218))

## 2.2.2

- The GitHub Action (`uses: arxdeus/xcross@v2`) is listed on GitHub Marketplace as [xcross iOS build](https://github.com/marketplace/actions/xcross-ios-build). Its description is shortened to fit the Marketplace limit. Inputs, outputs and behavior are unchanged.

## 2.2.1

- Native distribution signing: `xcross flutter build --release --ipa --export-method app-store` and `xcross compose build --configuration release --ipa --export-method app-store` provision an Apple Distribution certificate and an App Store profile for the team's real bundle id, including separate profiles for extensions. `--export-method ad-hoc` covers every registered iOS device. Distribution identities are separate from development identities and are never revoked automatically. Import an existing certificate and private key with `xcross auth --import-distribution identity.pem`. `xcross upload <ipa>` sends a signed build to App Store Connect through its Build Uploads API and waits for processing, without Transporter or a Mac. The CI integrations add `export-method` and optional upload, and signing-state exports include distribution identities. These paths have automated tests but have not yet been validated against a live Apple account. See [Distribution](docs/distribution.md).

- Official CI integrations that build and sign Flutter and Compose iOS apps on Linux and Windows runners: a GitHub Action (`uses: arxdeus/xcross@v2`, [`action.yml`](action.yml)), a GitLab CI/CD component ([`ci/gitlab`](ci/gitlab/README.md)) and a fastlane plugin, `fastlane-plugin-xcross` ([`ci/fastlane`](ci/fastlane/README.md)). They install a SHA-256-checked xcross release and the pinned Swift toolchain, extract the Darwin SDK from an Xcode `.xip` once and cache it, sign in with an App Store Connect API key and restore a saved signing identity, so CI never issues a new development certificate per run. GitHub and GitLab share one driver, [`ci/xcross-ci.sh`](ci/xcross-ci.sh), whose `export-signing-state` packs the identity into a CI secret. Releases move the `v<major>` tag the action is used by. See [CI/CD](docs/ci.md).

## 2.2.0

- Fix Flutter profile and release builds with SDKs that use recorded icon usage instead of ConstFinder, including Flutter 3.50. Icon tree shaking now consumes frontend compiler recordings while retaining compatibility with older Flutter SDKs.
- `xcross config validate` warns when an `environment.PATH` entry shadows the `clang`, `clang++` or `ld64.lld` that `xcross flutter doctor` selects, so native-assets hooks no longer silently pick a host-only toolchain ([#150](https://github.com/arxdeus/xcross/issues/150)).
- `xcross compose build` and `run` compile the Swift sources of the Xcode project's app target (its Compile Sources phase and synchronized folders) for a SwiftUI host, instead of the first `@main` App found anywhere under `iosApp`. A Swift package checkout inside the iOS app folder, such as `lottie-spm` under `build/SourcePackages/checkouts` or `.build/checkouts`, was compiled as the app, which then showed only the text "lottie-spm". Without a usable Xcode project, hidden folders, `build`, `DerivedData`, `SourcePackages`, `checkouts` and nested Swift packages are not searched, the shallowest `@main` App wins with a warning naming the others, and two at the same depth fail the build. A warning names Swift files the target lists but that are missing, and says when the folder scan is used instead of the target. `$(PRODUCT_BUNDLE_PACKAGE_TYPE)` and `$(PRODUCT_MODULE_NAME)` in the app's Info.plist expand to `APPL` and `Runner` without a warning. An image set or app icon the native asset catalog compiler cannot decode, such as an SVG, is left out of `Assets.car` with a warning naming it, instead of dropping every named image, color and the launch screen image. Such a catalog is not cached, so the warning shows on every build. ([#189](https://github.com/arxdeus/xcross/issues/189))
- Add `xcross flutter install` to build (default: `--release` AOT), sign, and install a persistent Flutter iOS app onto a connected device without launching a CoreDevice debugger session or requiring `xcross tunnel` over USB. Accepts `--profile`, `--debug`, or `--app <path.app>` to install a prebuilt bundle.
- **Breaking:** Apple ID sign-in always uses Omnisette remote anisette (`--anisette-url`, `XCROSS_ANISETTE_URL`, or the default server). The `--adi-library-dir` option of `xcross auth` and local Android ADI anisette are removed. Apple ID sessions saved with local ADI stop working: run `xcross auth --apple-id <email>` again. `xcross auth clean` still removes leftover ADI libraries from the config directory.
- **Breaking:** xcross no longer has package managers built in.
  - `xcross setup` reads [`setup/managers.yaml`](setup/managers.yaml) (fetched from the release tag, so the first run needs network) and runs the host's script after showing its source and SHA-256 and asking. macOS now uses `brew.sh`. `--manager <name>` picks an entry, `setup_managers:` in the config points at your own manifest, and an entry's optional `interpreter` runs scripts of any language. Scripts report off-`PATH` tool directories (`llvm=<dir>`, `swift=<dir>`) through `XCROSS_SETUP_RESULT`, which xcross records under `toolchains`.
  - `pymobiledevice3` is no longer installed at runtime. Migration: run `xcross setup`, or set `tools: pymobiledevice3:` in the config to an existing binary.
  - FVM's `.fvm/flutter_sdk` is no longer detected. Migration: set `roots.flutterSdk: .fvm/flutter_sdk` (or any version manager's per-project link) in `xcross_project.yaml` or under `xcross:` in `pubspec.yaml`.
  - Homebrew LLVM directories (`/opt/homebrew/opt/llvm`, `lld`) are no longer searched. Migration: re-run `xcross setup` (which records them), or put keg-only `llvm`/`lld` `bin` on `PATH` or in `toolchains.llvm`.
- `xcross compose build` and `run` build a native SwiftUI app kept in an Xcode project, such as `iosApp/iosApp.xcodeproj` beside a KMP `shared` module with no Compose on iOS, the way Xcode would. The bundle id, product name, versions, `INFOPLIST_FILE`, device family and asset catalog settings are read from the app target of the `*.xcodeproj` for the build configuration (`Debug`, or `Release` with `--configuration release`), layered as Xcode does (project xcconfig, project settings, target xcconfig, target settings, over `Configuration/Config.xcconfig` when the project does not reference it), with `$(inherited)`, `$(VAR)` and `${VAR}` expanded. Before, only `Configuration/Config.xcconfig` was read, so an app without one got the `com.example.<project>` bundle id and the project folder's name, and an `INFOPLIST_FILE` outside the usual places was ignored. A setting that expands to nothing, such as `${BUNDLE_ID}${TEAM_ID}` from an uncommitted xcconfig, falls back to the default with a warning to pass `--bundle-id`. The files of the target's Copy Bundle Resources phase (fonts, JSON, sounds, `.lproj` folders, every asset catalog) are copied into the app, skipping `Preview Content` (`DEVELOPMENT_ASSET_PATHS`) and, with a warning, files missing on disk and uncompiled storyboards (a skipped launch storyboard falls back to `UILaunchScreen`). A `gradlew` without the executable bit, as committed from Windows, runs through `sh` on macOS and Linux instead of failing with "Permission denied". On Windows, a SwiftUI host with Swift packages (such as `lottie-spm`) no longer fails with `PathNotFoundException` on `XcrossModuleWarmup/Warmup.swift`. ([#189](https://github.com/arxdeus/xcross/issues/189))
- The native `Assets.car` compiler writes the catalog the way Xcode's `actool` does, so IPAs built on Linux and Windows pass App Store Connect validation and show the right app icon on the Home Screen and in TestFlight without post-processing. Asset identifiers use actool's name hash instead of a sequential index, the rendition key format holds only the attributes in use, and the `BITMAPKEYS` index CoreUI uses to find renditions is written. Bitmap rows are aligned to 32 bytes, and LZFSE chunks stay under the 768 KiB that Apple's streaming decoder accepts, so the 1024×1024 marketing icon no longer decodes with black bands. Image sets and icons can be any format the compiler decodes (PNG at any bit depth, gray or palette, JPEG with EXIF orientation, GIF, BMP, TIFF, WebP, TGA, ICO), and HEIC, AVIF, PDF and SVG are left out with a warning naming the file. Integer color components such as `"1"` are read as 0-255 values, alpha included, the way actool reads them. Cached catalogs from earlier versions are rebuilt. ([#191](https://github.com/arxdeus/xcross/issues/191))
- `xcross compose build` and `run` find a SwiftUI `@main` host in an iOS app nested one level down, such as `app/iosApp` beside `app/shared`, the same layout the bundle id, Info.plist and entitlements were already read from. `--entry swift` no longer fails with "no SwiftUI `@main` App found" there, and the default `--entry auto` builds that host instead of generating an Objective-C runner around the Kotlin entry. The host's Swift packages are read from the nested `*.xcodeproj`, `xcross compose doctor` checks its imports, and `compose run --watch` rebuilds when its Swift sources change. A nested folder holding only Swift sources now counts as the iOS app too. The iOS app folder can also be set explicitly, with `--ios-app-dir <path>` on `compose build` and `run` or `ios_app_dir` in `xcross_project.yaml`, for layouts detection does not cover; a configured folder that does not exist fails the build instead of falling back to another app. ([#183](https://github.com/arxdeus/xcross/issues/183))
- On Linux, xcross resolves proxied `swift` and `swiftc` (swiftly and similar shims) to the selected toolchain by asking the Swift driver (`swift -print-target-info`). SwiftPM plugin builds no longer fail with "Circular swiftly proxy invocation" or "Could not locate the selected Swift executable `swift` on PATH", so putting the toolchain's `usr/bin` first on PATH is no longer needed. ([#185](https://github.com/arxdeus/xcross/issues/185))
- `xcross compose build` and `run` build the existing SwiftUI `@main` host in `iosApp/` when a project also has a Kotlin `ComposeUIViewController` entry, instead of generating an Objective-C runner around the Kotlin entry. The generated runner skipped the Swift app and its launch setup, and failed to link when a dependency needed the Swift runtime libraries. A new `--entry auto|swift|kotlin` option picks the entry point explicitly: `auto` (the default) prefers the SwiftUI host, and `--entry kotlin` restores the generated runner. That runner now also links the Swift runtime from the Darwin SDK and toolchain, so a KMP framework with Swift dependencies links without a SwiftUI host. ([#180](https://github.com/arxdeus/xcross/issues/180))
- `xcross compose setup` and `build` install Kotlin/Native versions that xcross has no pinned digest for, such as 2.4.21, instead of failing with "No pinned SHA-256 digest". xcross no longer keeps per-version SHA-256 digests for the Kotlin/Native archives, so any Kotlin release on Maven Central installs without an xcross update. Existing installs stay valid and are not downloaded again. ([#179](https://github.com/arxdeus/xcross/issues/179))
- When JetBrains has not published a Kotlin/Native archive xcross needs, `xcross compose` says so and names the Kotlin version, the missing archive and its URL, instead of failing after four download retries with "HTTP 404". For example, Kotlin 2.5.0 pre-releases ship no `macos-x86_64` archive, which Linux and Windows hosts need for the iOS platform libraries, so those versions are reported as not supported yet. Missing archives are detected before the other large archive is downloaded. ([#179](https://github.com/arxdeus/xcross/issues/179))

## 2.1.3

- Flutter iOS builds no longer fail with "call to main actor-isolated static method 'register(with:)' in a synchronous nonisolated context" when a plugin's `register(with:)` is `@MainActor`. The generated plugin registrant is now isolated to the main actor. ([#171](https://github.com/arxdeus/xcross/pull/171))
- `xcross update` refuses to install a damaged release archive instead of extracting partial files, and Xcode SDK payloads and Swift packages decode correctly with `archive` 4.7. ([#175](https://github.com/arxdeus/xcross/pull/175))
- Flutter apps launched from the debug adapter get `PWD` set to the launch `cwd`, so SwiftPM manifests that read `PWD` to find the host app (such as `permission_handler_apple`) resolve against the project instead of a stale directory. ([#176](https://github.com/arxdeus/xcross/pull/176))

## 2.1.2

- Linux and macOS release binaries ship a working `xcrun` again. Dart 3.14's `dart build cli` puts each executable's code in `lib/libdartaot<name>`, and the release copied only `bin/xcrun`, so it ran as a bare Dart runtime and Flutter native-asset builds failed with "Failed to find clang with xcrun". ([#165](https://github.com/arxdeus/xcross/issues/165))
- `xcross flutter run` on an iOS device shows the app's logs and starts hot reload again with Flutter 3.50. Dart 3.14's VM Service rejects requests whose `Host` is not loopback or its own bind address, so connecting through the device tunnel (`[fdxx::1]`) failed with "was not upgraded to websocket". Debug and profile launches now pass `--disable-service-origin-check`. If hot reload still cannot start, the app's `print` output is shown from the device log instead of going silent. ([#167](https://github.com/arxdeus/xcross/issues/167))
- `xcross flutter build` and `run` with `--flavor` use the Xcode build configuration of the selected flavor (such as `Debug-dev`), so its bundle identifier, build settings and resources apply instead of the default configuration's. ([#169](https://github.com/arxdeus/xcross/pull/169))
- The debug adapter launches Flutter apps in profile and release mode, not only debug, and forwards the launch configuration's environment to the child process. ([#170](https://github.com/arxdeus/xcross/pull/170))

## 2.1.1

- Flutter 3.50 builds with native assets compile again. Flutter 3.50 records code asset paths as `@rpath/...` install names, which xcross could not resolve to the built frameworks. ([#160](https://github.com/arxdeus/xcross/issues/160), [#161](https://github.com/arxdeus/xcross/pull/161))

## 2.1.0

- `xcross compose build` builds the Swift packages a SwiftUI host's app target declares in `iosApp/*.xcodeproj` and links and embeds them. Remote and local packages, C targets, resource bundles and binary targets go through the SwiftPM engine Flutter plugins build with, honoring Xcode's `Package.resolved`, into one `XcrossHostPackages.framework`. Resource bundles land in the app root and binary frameworks in `Frameworks/`. Packages used only by test or extension targets are skipped, and the app follows the app target's `IPHONEOS_DEPLOYMENT_TARGET` when it is above 15.0. Swift imports are checked twice before the Kotlin compile: against the SDK and the declared packages before anything is downloaded (only when every package's modules are known then, so a module a remote package brings in transitively, such as `FirebaseCore` from product `FirebaseAnalytics`, is never rejected early), and against the modules the packages actually built. `xcross compose doctor` counts imports resolved by packages, and `xcross compose run --watch` rebuilds when `project.pbxproj` or `Package.resolved` changes. Projects without packages build as before. CocoaPods are still not supported.
- The SwiftPM engine (package build, product assembly, and embedding of dynamic products, binary frameworks, static framework stubs and resource bundles) is shared by Flutter and Compose. Flutter output is unchanged.
- Apps whose Swift packages link a Swift runtime back-deployment library through `@rpath` now embed it in `Frameworks/` as Xcode does, from the Darwin SDK. Before, a package using `Span` (swift-collections 1.2 and later, `OrderedSet`) built for iOS below 26 shipped without `libswiftCompatibilitySpan.dylib`. `xcross sdk install` now keeps the iOS device and simulator back-deployment libraries of Xcode's toolchain (`usr/lib/swift-6.2` and `swift-5.5`, about 3 MB). With an SDK installed earlier the build warns and asks to re-run `xcross sdk install` once. Compose simulator builds also sign these loose dylibs.
- Compose Multiplatform SwiftUI hosts can import any module the Darwin SDK provides. xcross no longer checks a SwiftUI `@main` app's imports against a fixed list of frameworks (`SwiftUI`, `UIKit`, `Foundation`, ...), which silently built such apps as framework-only when they imported anything else, such as `CoreMotion`, `AVFoundation` or `MapKit`. Imports are resolved against the installed Darwin SDK and the KMP framework instead. Imports parse with attributes (`@testable`, `@preconcurrency`), access modifiers (`public import`), declaration imports (`import struct CoreImage.CIColor`) and submodules, and ignore comments and strings. Imports inside `#if canImport(...)` blocks are optional. An import the SDK cannot resolve, such as a CocoaPods or SwiftPM dependency, fails the build before the Kotlin compile with each module's `file:line`, and `xcross compose doctor` reports it under `Swift imports`. Implementation-detail modules such as `SwiftUICore` are rejected with a hint to import their public module (`SwiftUI`) instead, as swiftc requires. Choosing between several KMP framework modules now needs an exact `import <Framework>`, so `import SharedUI` no longer selects `Shared`. `xcross compose run --watch` also rebuilds when the SwiftUI host's `.swift` files change, not only Kotlin and Gradle sources. ([#155](https://github.com/arxdeus/xcross/pull/155))
- Flutter IPAs built on Windows and Linux now carry the app icon, launch screen, asset catalog and entitlements the way Xcode builds them. A pure-Dart `actool` compiles the app's image, color and app icon sets (including dark, tinted and alternate icons) into an LZFSE-compressed `Assets.car` and writes the same loose icons, `CFBundleIcons` and `NSAccentColorName` keys. A pure-Dart `ibtool` compiles simple launch storyboards into `Base.lproj/LaunchScreen.storyboardc`, keeping `UILaunchStoryboardName`; others fall back to `UILaunchScreen` with a warning. Device builds embed the target's `CODE_SIGN_ENTITLEMENTS` (and extensions' own) in the ad-hoc signature, and `xcross flutter run` enables the matching App ID capabilities. `UIDeviceFamily` follows `TARGETED_DEVICE_FAMILY`, and `PkgInfo`, the `DT*` Xcode/SDK keys and SwiftPM plugin resource bundles (privacy manifests) are added as Xcode does: resources copied from their sources (so SDWebImage's symlinked privacy manifest is a real file again), only bundles of linked targets, Xcode's bundle `Info.plist`, `.xib` resources compiled to the `.nib` `ibtool` writes, and repository line endings on Windows. The project's `AppDelegate.swift` and `SceneDelegate.swift` are still not compiled, which the README now documents. ([#149](https://github.com/arxdeus/xcross/issues/149))

## 2.0.9

- Strip native asset frameworks with `llvm-strip` in release and profile builds. Flutter's `install_code_assets` runs the `strip` found on PATH, which on Linux is GNU strip and fails on Mach-O (`file format not recognized`) for code assets such as `super_native_extensions`. ([#141](https://github.com/arxdeus/xcross/issues/141), [#142](https://github.com/arxdeus/xcross/pull/142))
- `xcross setup` on Linux no longer accepts a PATH `ld64.lld` that cannot link for iOS (such as the Swift toolchain's) as the fixed linker, so it installs lld 19+ instead of falling back to an older lld that miswires Objective-C selector stubs. ([#142](https://github.com/arxdeus/xcross/pull/142))

## 2.0.8

- Match a development certificate's serial against the team's certificate list locally. Apple's Developer Services returns an empty page for `filter[serialNumber]`, so after issuing a certificate xcross failed with "Development certificate serial … is not on the team after issuance" and a later run could revoke the team's certificates. ([#140](https://github.com/arxdeus/xcross/pull/140))

## 2.0.7

- Default Apple ID login to Omnisette Mac anisette (`https://mac-ani.jkcoxson.com`, overridable with `--anisette-url` / `XCROSS_ANISETTE_URL`) because Apple’s GSA now rejects Android-identifying clients (`-80046`). `--adi-library-dir` remains a legacy opt-in to local Android ADI.
- Add `xcross compose build --framework` to build only the Kotlin/Native framework of a Compose Multiplatform project, whatever entry point its sources declare. A host app that xcross does not assemble, such as a SwiftPM package built with xtool, links the framework itself; before, a project with a Kotlin `ComposeUIViewController` entry always compiled an Objective-C runner against it, which fails when that entry is not a top-level `MainViewController()` function.
- Pin the Kotlin/Native 2.4.20 archive digests, so `xcross compose setup` installs the compiler for projects on Kotlin 2.4.20 instead of refusing with "No pinned SHA-256 digest".

## 2.0.6

- Reuse an existing pymobiledevice3 pairing for wireless runs. xcross now looks for `remote_<UDID>.plist` in `~/.pymobiledevice3` (and `$XDG_DATA_HOME/pymobiledevice3` on Linux) instead of `$HOME`, so wireless runs on iOS 27+ no longer re-advertise for device-initiated pairing after `lockdown remotepairing --pair` over USB, and saved-pairing reconnects in `xcross tunnel --wifi` work again. ([#132](https://github.com/arxdeus/xcross/pull/132))

## 2.0.5

- Sign in to Apple again after GrandSlam began refusing (-80045) sign-ins whose client info platform does not match the anisette: xcross now presents Android client info matching its Android-derived local anisette. Apple Root CA - G3 is trusted for `gsd.apple.com` on Linux and Windows, and the HTTP 403 Apple now returns for SMS two-factor under Android anisette is explained with a fix (add a trusted Apple device). ([#127](https://github.com/arxdeus/xcross/pull/127))

## 2.0.4

- Find the python that a pipx (or other virtualenv) install of `pymobiledevice3` runs on when starting the RSD tunnel daemon. xcross no longer warns "no python >= 3.13 with pymobiledevice3 found" when the CLI's own interpreter is 3.13 or newer, and candidate interpreters are probed concurrently. ([#121](https://github.com/arxdeus/xcross/issues/121))

## 2.0.3

- Build and run Flutter iOS apps in `--profile` and `--release` mode from Linux, Windows and macOS, x64 and arm64, like `flutter build ios`/`flutter run`: whole-program AOT kernels with flutter_tools' arguments and Dart plugin registrant, `App.framework` from the iOS `gen_snapshot` (on Linux and Windows the compiler [arxdeus/xcross_gen_snapshot](https://github.com/arxdeus/xcross_gen_snapshot) builds for that Flutter version and proves byte-identical to Flutter's), dSYMs next to the `.app`, `--split-debug-info` and `--obfuscate`. Profile runs serve the VM Service for DevTools.
- Revalidate a cached iOS `gen_snapshot` against its release once a day, so a compiler republished for the same Flutter version replaces the cached one; offline builds keep using the verified cache. A manifest schema newer than this xcross asks for `xcross update`.
- Add `xcross flutter precache` to fetch iOS engine artifacts and AOT compilers ahead of the first build, and report in `xcross flutter doctor` whether a release and profile compiler is shipped, cached, pinned, published, or missing.
- Add `xcross cache prune` to remove cached Flutter engine artifacts and AOT compilers for engines no discoverable Flutter SDK uses (`--dry-run`, `--older-than <days>`).

## 2.0.2

- Sign apps that embed resource-only `.bundle` directories, such as `GoogleCastCoreResources.bundle` inside `GoogleCast.framework` or SwiftPM `<Package>_<Target>.bundle` resource bundles. Device runs no longer fail at "Signing app" with "unsupported nested code bundle". These bundles hold no code, so they are sealed as resources of the enclosing bundle like `codesign` does. A `.bundle` that declares an executable or contains Mach-O code is still rejected. ([#118](https://github.com/arxdeus/xcross/issues/118))
- Exit as soon as a command finishes. A leftover stdin subscription, socket, HTTP client, timer or child process (for example after `q` in a run session or an auth failure) no longer keeps the CLI hanging. ([#112](https://github.com/arxdeus/xcross/pull/112))
- Stop Windows plugin builds failing with "could not build Objective-C module 'UIKit'" or "module 'UIKit' is defined in both". The SDK Clang modules the plugins import are now built once before the parallel build, and a build that still loses a module cache race is retried. ([#117](https://github.com/arxdeus/xcross/pull/117))
- Retry a Windows `swift package resolve` that crashes with an access violation (`0xC0000005`) on large plugin graphs. ([#114](https://github.com/arxdeus/xcross/pull/114))

## 2.0.1

- Resolve `packages/<package>/...` shader and font paths in a package's `pubspec.yaml` inside that package's `lib/` directory, like `flutter build`. Apps depending on `material_ui` (for example through `cached_network_image`) no longer fail with "shader not found: packages/material_ui/packages/material_ui/shaders/ink_sparkle.frag". ([#110](https://github.com/arxdeus/xcross/issues/110))

## 2.0.0

- **Breaking:** split `xcross clean` into per-area commands. `xcross flutter clean` clears the project's native asset and SwiftPM build caches (what `xcross clean` used to do, now for both device and simulator targets). `xcross compose clean` clears the Compose project's xcross build output and Kotlin/Native caches. `xcross sdk clean` removes the installed Darwin Swift SDK along with leftover backup and staging copies. The top-level `xcross clean` is gone.
- **Breaking:** rename `xcross auth clear` to `xcross auth clean`. The old spelling now fails with a pointer to the new one.
- **Breaking:** replace `xcross doctor` with `xcross flutter doctor` and `xcross compose doctor`, each checking only the dependencies its own framework needs.
- **Breaking:** require Swift 6.4 or newer on Linux and Windows. `setup`, `sdk install` and `doctor` reject older swift.org toolchains. macOS stays on the Xcode-paired Swift.
- **Breaking:** resolve SwiftPM dependencies natively. xcross no longer clones URL dependencies or rewrites them to path dependencies. SwiftPM resolves the whole plugin graph itself and an xcross manifest compiler applies host fixes to every manifest it evaluates, without touching `Package.swift`.
- Run on a device without a network after the first online run. When Apple's Developer Services cannot be reached, or the saved Apple ID session has expired, xcross signs with the cached certificate and provisioning profile for that app instead of failing, and says what to do when the cache cannot cover the run (no profile yet, device not in it, expired). `XCROSS_OFFLINE=1` skips Apple entirely. A 20-second cap on the Apple ID access check keeps a dead network from stalling the run.
- Ask on an app's first device build whether to register the original bundle id or an `XCR-` prefixed one, and save the answer as `bundle_id` under `xcross:` in `pubspec.yaml` (or in `xcross_project.yaml` for Compose). CI and IDE debug sessions use the saved value, falling back to the prefixed id only when nothing is saved. `XCROSS_BUNDLE_ID=original|prefixed` overrides it for a run.
- Stop reusing Flutter SDK engine artifacts left over from an older engine. After a Flutter upgrade on Linux or Windows, `flutter precache --ios` artifacts are never refreshed, so xcross shipped a stale `Flutter.framework` that rejected the app kernel with "Invalid SDK hash" and showed a black screen. xcross now reuses SDK iOS artifacts on Linux and Windows only when the framework's `FlutterEngine` revision matches the SDK engine (Flutter rewrites `ios-sdk.stamp` there without refreshing the files, so the stamp is only trusted on macOS). Host snapshots and the patched SDK are checked against `flutter_sdk.stamp`. Mismatched artifacts are fetched into the xcross cache with a one-time warning naming the refresh command, and a Dart SDK from another engine is flagged too. ([#93](https://github.com/arxdeus/xcross/issues/93))
- Group doctor output into project, toolchain, and deployment sections with a status header, aligned rows, dimmed locations, and a spinner while each section runs.
- List every Compose requirement individually in `xcross compose doctor`, and report a missing Kotlin/Native download as a warning since the first build fetches it.
- Build, sign, self-update and install natively on Windows ARM64, including Apple ID login through ADI. `install.ps1` picks the ARM64 asset even from an emulated x64 PowerShell, and releases ship `xcross-windows-arm64.zip`.
- Compile Flutter shaders with the host `impellerc` like `flutter build`, so ink sparkle, stretch and app or package `shaders:` entries load at runtime. Tree shake icon fonts in profile and release builds behind `--[no-]tree-shake-icons`.
- Expand SwiftUI, `#Preview` (including UIKit and widget previews) and FoundationModels macros through the Open Apple Macros server. Release bundles ship it prebuilt from the pinned [arxdeus/OpenAppleMacros](https://github.com/arxdeus/OpenAppleMacros) fork, so the first build no longer compiles swift-syntax. Source and `pub` installs build the pinned revision once and cache it. `tools.OpenAppleMacrosServer` points xcross at another server.
- Split Windows setup into winget, Scoop, Chocolatey and direct scripts, confirm setup scripts before running them, and install the pinned LLVM into `XCROSS_LLVM_DIR` when another LLVM is on `PATH`.
- Preserve Flutter package licenses across iOS builds, for apps with and without native hooks, keeping compiler definitions and flavors. ([#94](https://github.com/arxdeus/xcross/pull/94))
- Keep the banner link visible on dark Linux terminal themes. ([#80](https://github.com/arxdeus/xcross/issues/80))

## 1.5.1

- Resolve the Dart launcher per host platform in `xcross update`, and harden launcher resolution and batch launches.
- Run integration and Compose workflows on every push and fork PR without cancelling running jobs.

## 1.5.0

- Build and run real Compose Multiplatform apps on a device from Linux and Windows: stage Compose resources, honour static frameworks, keep sibling project klibs in the link, expand `$(VAR)` build settings in Info.plist, and find nested `iosApp` layouts.
- Speed up Compose debug links with per-library Kotlin/Native compiler caches, reuse the Gradle daemon, and compile plus dump dependencies in one Gradle invocation.
- Link Compose apps on Windows with the official LLVM installer: fall back to `llvm-ar` when `llvm-libtool-darwin` is missing, and drop Kotlin/Native platform klibs Gradle resolves from a second distribution.
- Link the iOS compiler runtime into the Compose runner, fixing `___isPlatformVersionAtLeast` on Linux.
- Sign an App ID the team already owns under its real bundle id instead of an `XCR-` qualified one, so Sign in with Apple, passkeys, push and associated domains keep working.
- Enable the App ID capabilities a Compose app's entitlements declare, for the app and its extensions, and sign with the app's declared entitlements where the profile grants a wildcard.
- Only delete provisioning profiles xcross created, or a lone development profile occupying the App ID's only slot. Release profiles are never deleted.
- Repair Windows Flutter iOS builds and debug sessions, recover missing SwiftUI `State` macros in staged sources, and reject native asset framework symlinks that escape the framework.
- Make `examples/flutter_example` build on Linux: answer `xcrun --version`, shim `ar`, and prefer a clang new enough for the SDK's libc++.
- Rewrite `arm64e.x1` stub targets so Xcode 27 SDKs link with released `ld64.lld`.
- Render dim and TUI text readably on dark terminal themes.
- Add a Compose integration workflow that builds `examples/compose_app` on Linux and Windows.

## 1.4.5

- Stop cold Flutter iOS builds deadlocking on `git cat-file --batch`: read the process output while the requests are still being written, so a symlink-heavy SwiftPM checkout no longer fills the pipe buffer and hangs the build indefinitely.
- Cache SwiftPM plugin builds on `main` under one stable key per toolchain, so a push refreshes a single cache entry instead of accumulating one per run.

## 1.4.4

- Report the reason behind an app's `SIGABRT` on device: stream the device log over plain usbmux, always retain a bounded history, and print the abort reason (or the last device lines) with the crash.
- Bump `archive` from 4.2.0 to 4.3.0.
- Document the configuration section and warn against using a primary Apple ID for xcross auth.

## 1.4.3

- Speed up incremental Flutter iOS builds substantially: only prebuild the Swift interop targets the aggregate can actually reach, skip the interop re-plan when the build manifest already carries the search paths, and derive generated-file timestamps from their content so staged sources and vendored manifests stop invalidating SwiftPM on every run.
- Reuse one Flutter tool workspace across builds instead of a per-build temporary directory, and stop clearing the native-assets output, so `flutter assemble` no longer re-runs every build hook each time.
- Stop bounding SwiftPM resolve and `swift build` by wall clock, and drop the integration job timeout: a cold dependency graph is slow rather than stuck, and the cap turned that into a failure.
- Surface Apple rate limits, unify the `akd` client identity, and disable GrandSlam connection reuse to avoid proof-stage HTTP 429.

## 1.4.2

- Point GrandSlam anisette `X-MMe-Client-Info` at `akd/1.0` instead of an Xcode identity.
- Prebuild planned Swift interop targets and re-plan the Swift build with those search paths, so `cloud_firestore` finds `FirebaseFirestore` on a cold Windows build.
- Bound SwiftPM resolve, git clones, and binary-artifact downloads, fail instead of hanging on invisible git credential prompts, and surface SwiftPM's stdout diagnostic when resolve fails.

## 1.4.1

- Vendor transitive SwiftPM dependencies faithfully: keep `.package(path:)` unnamed for manifests older than swift-tools-version 5.2, and initialize git submodules in vendored checkouts (fixes `flutter_image_compress`).
- Preserve chained-fixup metadata when repairing Objective-C selrefs, fixing a launch crash in `dyld4::PrebuiltObjC` on apps linked with lld 19 or newer.
- Install lld from apt.llvm.org (`llvm.sh`) in the apt setup script instead of the distro `lld` package, register an unversioned `ld.lld` through update-alternatives, and verify the linker in the dnf and pacman ones.
- Report the resolved linker version in `xcross doctor`.

## 1.4.0

- Add `xcross config` with an interactive terminal config editor and a dynamic, script-driven setup flow.
- Support local installer builds and avoid running setup during installation.
- Prefer build tool shims in `xcrun` resolution and use native executable compiler aliases for Windows native assets.
- Repair Objective-C fast stubs sharing a selref when one stub can relocate, fixing incremental SwiftPM relinks on Linux.
- Vendor URL dependencies declared by vendored SwiftPM packages using cached git checkouts, including transitive package manifests.
- Improve cross-platform SwiftPM dependency resolution, binary artifact recovery, symlink materialization, and long-path staging.
- Reuse content-validated SwiftPM plugin builds and stabilize interop flags across build retries.

## 1.3.6

- Repair Kotlin native-asset builds on Linux, including Objective-C small-stub arguments and Mach-O fast-stub rewriting.
- Strengthen release update verification, rollback, and recovery of missing native libraries.

## 1.3.5

- Normalize native asset framework install names and Mach-O dylib references for correct runtime loading.
- Cache SwiftPM build identities and artifact-junction capabilities to reduce repeated build work.
- Strengthen toolchain and SDK cache invalidation using filesystem change metadata.
- Update the examples repository reference.

## 1.3.4



- Add `xcross clean` to clear project-local native asset and SwiftPM build caches while preserving shared caches and unrelated build output.
- Expand `xcross doctor` with Windows iOS tool checks and remediation guidance.
- Prevent source-update cleanup from deleting active temporary directories owned by concurrent xcross operations.
- Update the examples repository reference.

## 1.3.3

- Add `xcross doctor` with cross-platform checks and remediation guidance for required and optional tooling.

## 1.3.2

- Stabilize Flutter iOS builds on Windows with native-asset tool shims, `xcrun` compatibility, shorter SwiftPM workspaces, reusable staged builds, and resilient transitive binary-artifact recovery.
- Simplify SwiftPM artifact handling and improve release installation, tool-output parsing, linker argument forwarding, and cross-platform integration coverage.
- Move examples to the dedicated examples repository and update package dependencies.

## 1.3.1

- Fix Flutter iOS native-asset builds on Windows by using the resolved LLVM Clang as the `cc` host compiler and falling back from unavailable `llvm-otool` to `llvm-objdump` with compatible Mach-O inspection arguments.

## 1.3.0

- Expand Flutter iOS compatibility with SwiftPM Firebase support, packaged native assets, dependency fonts, resilient Swift interop targets, correct UIScene window attachment, and support for read-only Flutter SDKs.
- Improve Flutter launch and hot-reload reliability with transport-specific VM Service binding, immediate session controls while hot reload prepares, clearer diagnostics, and safer device log streaming.
- Make wireless device sessions more reliable by bounding Developer Disk Image mounts, shortening timeout recovery, and restarting stale Wi-Fi tunnel daemons.
- Improve update cleanup so stale source-build clones are always removed.

## 1.2.2

- Phase release and update identity work so source-ref installs report injected normalized refs, tagged release archives report the release tag, and unreleased builds stay clearly marked until the next official update.
- Build Linux and Windows release artifacts through the shared compile-time identity wrapper, remove the hardcoded dev version fallback from stamped release automation, and keep unreleased installs returning to the latest official release.

## 1.2.1

- Replace the old tag-only update selector with `--ref`, so release tags still install verified release assets while branch and commit refs build from source before the same atomic install step.

## 1.2.0

- Add first-class wireless device support with `xcross tunnel --wifi` and
  `xcross flutter run --wifi`. xcross can bootstrap RemotePairing over a trusted
  USB connection, reconnect saved wireless pairings, or advertise the host for
  cable-free pairing on iOS 27+, then start a TCP RSD tunnel and mount the
  Developer Disk Image automatically. (#29)
- Discover wireless devices through `pymobiledevice3 tunneld`, route installs,
  app lookup, DDI mounting, and launches through the correct RSD transport, and
  surface actionable pairing, mDNS, Python, privilege, and tunnel diagnostics.
  (#29)
- Launch the exact account-qualified bundle id produced during signing and
  installation instead of guessing from installed apps. This avoids attaching
  to stale xcross builds or production/TestFlight builds with the same base
  bundle id, which could cause kernel-version errors or denied debugging. (#28)
- Complete App Groups support for share and action extensions. Xcode 16 synced
  folders and localized resources are handled correctly, Swift module names
  match extension principal classes, host and extensions use the same group and
  callback URL scheme, and Apple ID signing creates and attaches groups
  automatically. (#27)
- Treat the issued provisioning profile as the source of truth for App Group
  entitlements. App Store Connect API keys can use a group attached manually by
  passing `XCROSS_APP_GROUP`, while unsupported group creation no longer blocks
  an otherwise valid install. (#27)
- Retry Linux package installation after refreshing a stale APT index. (#29)

## 1.1.2

- Build, embed, sign and install iOS **app extensions** (share and action
  extensions). Extension targets are read from the Xcode project, compiled
  against the Darwin SDK, embedded at `<App>.app/PlugIns/<Name>.appex`, and
  each is given its own App ID and provisioning profile. This is what lets
  plugins such as `receive_sharing_intent` appear in the iOS share sheet.
  See `docs/app-extensions.md`. (#23)
- Resolve the bundle id from the **application** target rather than the first
  `PRODUCT_BUNDLE_IDENTIFIER` in `project.pbxproj`. A project with a share
  extension usually lists the extension's first, so xcross signed, installed
  and launched the extension instead of the app, showing a blank screen. (#23)
- Expand `$(MARKETING_VERSION)` and `$(CURRENT_PROJECT_VERSION)` from the
  application target's build settings. The default `ios/Runner/Info.plist`
  references both, so apps were shipping a literal `$(MARKETING_VERSION)` as
  their version string. Embedded extensions inherit the app's versions, which
  iOS requires them to match.
- Register App Groups declared by an app or its extensions, qualified per
  account (`group.XCR-<TEAM>.…`) because App Group ids are globally unique.
  Enabling the capability on the App IDs is still a manual step on
  developer.apple.com; xcross reuses an existing group, so the next run picks
  it up.

## 1.1.1

- Detect a Swift toolchain that no longer matches the installed Darwin SDK.
  `xcross sdk install` patches the SDK with the selected toolchain's clang
  headers, so switching Swift afterwards made every plugin build fail with
  "this SDK is not supported by the compiler" and no mention of the SDK.
  The toolchain is now recorded at install time and checked before building,
  with a message naming the cause and the command that fixes it.
- Require Swift on `PATH` before `xcross setup` and `xcross sdk install`,
  which previously failed only after a sudo prompt and a full package
  transaction, or after extracting tens of gigabytes.
- Verify the Xcode archive before `xcross sdk install` removes the previous
  SDK, so a wrong path or a partial download no longer leaves the host with
  no SDK at all.
- Fail the Windows release job on failing tests, and fix the 7 Windows-only
  test bugs that gap had been hiding.

## 1.1.0

- Add Compose Multiplatform support: `xcross compose setup`, `xcross compose
  build`, and `xcross compose run` build, sign, install, and launch Kotlin
  Multiplatform iOS frameworks and `.app` bundles from Linux and Windows,
  with a `--watch` rebuild loop and fingerprinted builds that skip `konanc`
  when nothing changed.
- Provision and patch the Kotlin/Native toolchain for cross-host iOS builds:
  spoof Apple host checks, stage an Apple toolchain and the real compiler-rt
  archives, keep dependency resolution off the network, and disable
  Apple-only debug transparent stepping.
- Pass explicit `-arch` and `-platform_version` through the Swift runner
  link, and degrade a missing Windows `dsymutil` to a no-op.
- Build `sharedDarwinSource` Flutter plugins from their `darwin/` directory,
  and warn instead of silently dropping a plugin whose iOS manifest is
  missing.
- Generate and run the Dart plugin registrant, so federated plugins that
  register through `dartPluginClass` no longer fail at first use.

## 1.0.5

- Enhance Windows SwiftPM support and normalize staged plugin manifests.
- Synthesize fallback Clang/Swift modules for SwiftPM checkouts, including
  nested modules, module shims, and Swift interop headers for Objective-C
  and Swift consumers.
- Infer fallback module topology and linkage from sources, and preserve
  source fallback module names across rebuilds.
- Implement `#Preview` through a compiler plugin instead of patching plugin
  sources.
- Make Flutter plugin staging incremental, staging only iOS-reachable
  package entries, pruning entries the filter no longer stages, and skipping
  development-only trees and `pigeons/`.
- Keep binary files out of the sync transform, and preserve checkout symlink
  identity and materialized checkout placeholders.
- Forward symlinked headers and avoid a Clang module lock deadlock on
  Windows.
- Skip cross-host Swift interface verification.

## 1.0.4

- Resolve Flutter package configs from workspace roots.
- Pin the iOS SDK and sysroot for Flutter plugin linking, and expose Flutter
  headers to Objective-C plugins.
- Propagate the project's iOS deployment target through SwiftPM builds and
  generated app metadata.
- Normalize SwiftPM linker flags and stage normalized manifests for plugin
  builds.
- Skip generated imports for FFI-only Flutter plugins.

## 1.0.3

- Teach `xcross setup` to install host requirements on macOS via Homebrew
  and to verify the Windows toolchain more clearly.
- Find Homebrew LLVM/`lld` installs on Apple Silicon and Intel Macs when
  resolving Darwin SDK link tools.
- Recommend using a separate Apple account for auth in the README.

## 1.0.2

- Recover automatically when `tunneld` refuses to create an RSD tunnel:
  `xcross flutter run` now mounts the Developer Disk Image and starts a
  lockdown tunnel itself instead of stalling 60s and silently degrading to
  the userspace transport.
- Say why hot reload is unavailable, and answer `r`/`R` with that reason
  instead of ignoring the keypress.

## 1.0.1

- Add `xcross auth clear` to sign out: deletes the saved App Store Connect
  key, the Apple ID session and its machine attestation state, and every
  certificate, private key, and provisioning profile xcross minted.
- Reject unexpected positional arguments to `xcross auth` instead of silently
  starting an Apple ID login.
- Accept certificates and profiles Apple minted up to an hour ahead of a
  lagging host clock, and name both clocks in the error when it is worse.

## 1.0.0

- Build, sign, install, launch, and hot-reload Flutter iOS apps natively on
  Linux and Windows.
- Support Swift Package Manager Flutter plugins on both hosts.
- Apple ID/password login on Linux and Windows via Android ADI / Anisette, or
  App Store Connect API keys on either host.
- Remove the xtool runtime completely; xcross now owns Darwin SDK setup and
  uses the native device pipeline.
- Add `xcross --version`, stamped from the git tag at release build time.
- Add `xcross update` to self-update an installed xcross from the latest
  GitHub release, verified against the release's `SHA256SUMS.txt`.
- Print a cached, once-a-day "update available" hint on other commands;
  disable it with `XCROSS_NO_UPDATE_CHECK`.
