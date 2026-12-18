---
title: Project dependencies
description: Prepare your app's packages, native plugins and iOS dependencies before building with xcross.
---

Start in your app directory. Use your framework's package manager to add or change dependencies, then run the matching `xcross` command. The project files determine which native iOS tools you need.

## Flutter

```sh
flutter pub get
xcross flutter build --no-pub
```

Normally `xcross flutter build` resolves packages for you. Use `--no-pub` only when they're already up to date. If your app has `ios/Podfile`, install [CocoaPods](requirements.md#cocoapods). Without a Podfile, xcross can build Swift packages and [supported plugin podspecs](flutter-plugins.md#cocoapods-only-plugins).

## DartNative

```sh
dn pub get
xcross dn doctor
```

Use the [DartNative SDK](dartnative.md), not `flutter pub get`. Keep the `ios/Podfile` created by `dn create`. If the doctor reports a missing iOS binding after an SDK change, [refresh the SDK and package files](dartnative-doctor.md#fix-sdk-and-toolchain-errors).

## Compose Multiplatform

```sh
xcross compose setup
xcross compose doctor
```

Run these in the Gradle project root. Check the [Kotlin version and compiler](kotlin-native.md) and make sure xcross selected the [right project and iOS app folder](compose-project.md). A [SwiftUI host](compose-swiftui.md) can have its own Swift packages or Podfile.

## Swift and Xcode

```sh
xcross swift doctor
xcross swift build
```

For [SwiftPM apps](swift.md#swiftpm-apps), check the selected product and dependencies in `Package.swift`. For an [Xcode project](swift.md#native-xcode-projects), check the active scheme and target. If a package contains prebuilt frameworks, make sure they support the [device or simulator target](architecture.md#choose-an-ios-target).

## When dependencies change

Resolve the packages again and rebuild the app. Hot reload can't add a native plugin to an already installed binary. If a dependency fails to download, check access to its repository and see [SwiftPM troubleshooting](swiftpm.md) or [CocoaPods setup](requirements.md#cocoapods).
