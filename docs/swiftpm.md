---
title: SwiftPM
description: Build iOS apps with Swift packages, choose an iPhone or Simulator target and fix common dependency errors.
---

Run the usual `xcross` command from your project directory. Swift Package Manager (SwiftPM) resolves your dependencies and uses Swift Build by default to compile them for iOS. You don't need to run `swift build` separately or change `Package.swift` to use xcross.

## Build your app

```sh tab="Swift"
xcross swift doctor
xcross swift build
```

```sh tab="Flutter"
xcross flutter doctor
xcross flutter build
```

```sh tab="Compose"
xcross compose doctor
xcross compose build
```

| Project | Where to manage packages |
| --- | --- |
| [Swift or Xcode](swift.md) | Add dependencies to `Package.swift` or to the app target in Xcode. Check that the selected product or target uses the package. |
| [Flutter](flutter-plugins.md) | Add plugins to `pubspec.yaml`. `xcross flutter build` runs `flutter pub get` by default. If your project has an `ios/Podfile`, also install [CocoaPods](requirements.md#cocoapods). |
| [Compose with a SwiftUI host](compose-swiftui.md#swift-packages) | Add the package to the iOS app target. Packages used only by tests or extensions aren't included in the app build. |

After adding or updating a native dependency, rebuild the app. Flutter hot reload can't add a plugin to an installed app.

## Choose a SwiftPM backend

For Swift, Flutter and Compose, `--swift-backend` affects only SwiftPM package builds. Use it with `build`, `run` or `install` when building from source, not with `--app`.

```sh
xcross swift build --swift-backend native-legacy
```

`native-legacy` selects SwiftPM's `native` backend. To make it the project default, set `swift_backend` at the top level of `xcross_project.yaml`:

```yaml
swift_backend: native-legacy
```

If `xcross_project.yaml` is absent, xcross looks for `xcross_project.yml`. If neither file exists, set the option in `pubspec.yaml` instead:

```yaml
xcross:
  swift_backend: native-legacy
```

The flag overrides the project setting. Use `--swift-backend swiftbuild` to switch back to Swift Build for one command.

## Choose a destination

The default is a physical iPhone. To build for an Apple Silicon iOS Simulator, add `--target-platform simulator` to your build command. For example:

```sh
xcross flutter build --target-platform simulator
```

Flutter simulator builds are debug only. You can build a simulator app on any supported host, but you need macOS to run it. A simulator build won't run on an iPhone, even if both use arm64. Rebuild with `--target-platform iphone` instead of re-signing it.

## Set up the iOS SDK

On **macOS**, Swift packages use the iOS SDK in the selected Xcode installation. Command Line Tools alone don't include the iPhone or Simulator SDK. Check that the SDK for your destination is available:

```sh
xcode-select -p
/usr/bin/xcrun --sdk iphoneos --show-sdk-path
/usr/bin/xcrun --sdk iphonesimulator --show-sdk-path
```

If you have more than one Xcode installation, set `DEVELOPER_DIR` in the terminal where you run xcross. Adjust the path to match your installation:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
```

On **Linux and Windows**, install Swift and the [Darwin SDK](darwin-sdk.md) before building. If xcross reports missing platform or SDK settings, reinstall the SDK from a full Xcode archive. Replace the example path with the location of your download.

```sh tab="Linux"
xcross sdk install ~/Downloads/Xcode.xip
```

```powershell tab="Windows"
xcross sdk install C:\Downloads\Xcode.xip
```

If your project also needs the Darwin SDK for native assets or app compilation, follow the [SDK installation instructions](darwin-sdk.md#install) for your host. Repeat the installation after switching Swift toolchains.

## Deployment target

Check the minimum iOS version in your app and its dependencies. A package that requires a newer version of iOS can prevent the app from running on older devices.

- **Swift:** Check the `platforms` declaration in `Package.swift` and the app target's deployment settings.
- **Flutter:** Check `IPHONEOS_DEPLOYMENT_TARGET` in Runner. If it's unset, xcross uses `MinimumOSVersion` from `ios/Flutter/AppFrameworkInfo.plist`, then iOS 13.0 as a fallback. xcross raises the target for Swift package requirements and, without an `ios/Podfile`, for supported podspecs. With a Podfile, CocoaPods checks pod requirements, so you may need to raise the iOS version in both the Podfile and Runner.
- **Compose:** The minimum is iOS 15.0 unless the app target specifies a higher version.

To keep supporting an older device, choose a package version that supports its iOS version. To check the built app, run `xcross inspect` with the path printed by the build:

```sh
xcross inspect ./MyApp.app
```

## Binary targets and xcframeworks

If a package includes an `.xcframework`, it needs an arm64 library for the [selected destination](architecture.md#choose-an-ios-target). An iOS device library and a Simulator library are different builds. If only the device library is available, build for iPhone or choose a package release that also supports the Simulator.

xcross includes the required frameworks, package resources and privacy manifests in the app. A static library is linked into the app, so you won't see a separate `.a` file in the bundle.

## Troubleshooting

### A private package won't download

xcross doesn't prompt for Git credentials during a build. Make sure your SSH agent or credential helper can access the repository from the terminal or CI job that runs xcross. Check the first `error:` in the build output for the failing URL and revision.

### SwiftPM reports an invalid ZIP

Check the binary target URL in `Package.swift`. It should return the archive, not a sign-in page or an error page. If the download was interrupted, retry the build.

### A Flutter plugin still fails after an update

If the build keeps using an old plugin version, or Windows repeatedly reports `could not build Objective-C module 'UIKit'`, clear the project's build caches and rebuild:

```sh
xcross flutter clean
xcross flutter build
```

This clears the project's native asset and SwiftPM caches for both destinations. It doesn't remove the installed SDK. See [Caching](caching.md#per-project-clean) for other projects.

### An older iPhone reports a missing Swift library at launch

If the missing file is `libswiftCompatibilitySpan.dylib` or `libswift_Concurrency.dylib`, reinstall the [Darwin SDK](darwin-sdk.md#install) with your current Swift toolchain. Rebuild, sign and reinstall the app on the device.
