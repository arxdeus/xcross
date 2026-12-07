// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'package:meta/meta.dart';

/// The iOS subset required by Swift's Linux cross-SDK protocol.
@internal
const sdkIncludedRoots = <String>[
  'Developer/Platforms/iPhoneOS.platform/Developer/SDKs',
  'Developer/Platforms/iPhoneOS.platform/Developer/Library/Frameworks',
  'Developer/Platforms/iPhoneOS.platform/Developer/Library/PrivateFrameworks',
  'Developer/Platforms/iPhoneOS.platform/Developer/usr/lib',
  'Developer/Platforms/iPhoneSimulator.platform/Developer/SDKs',
  'Developer/Platforms/iPhoneSimulator.platform/Developer/Library/Frameworks',
  'Developer/Platforms/iPhoneSimulator.platform/Developer/Library/PrivateFrameworks',
  'Developer/Platforms/iPhoneSimulator.platform/Developer/usr/lib',
  'Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift',
  'Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift_static',
  'Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/clang',
  'Developer/Toolchains/XcodeDefault.xctoolchain/usr/include',
  ...sdkSwiftBackDeployRoots,
];

/// The Swift runtime back-deployment libraries Xcode's "Copy Swift Standard
/// Libraries" step embeds in `.app/Frameworks` when an app built for an
/// older iOS links one through `@rpath` (see `SwiftBackDeployLibraries`).
///
/// `swift-6.2` holds `libswiftCompatibilitySpan.dylib` (Span on iOS < 26,
/// about 200 KB) and `swift-5.5` holds `libswift_Concurrency.dylib` (Swift
/// concurrency on iOS < 15, about 3 MB for both platforms), which a Flutter
/// app targeting iOS 13 or 14 needs. `swift-5.0` (about 23 MB) is left out:
/// it only serves iOS < 12.2, below every deployment target xcross builds
/// for. Only the iOS device and simulator platforms are kept. An Xcode
/// without one of them simply contributes nothing.
@internal
const sdkSwiftBackDeployRoots = <String>[
  '$sdkToolchainRelativePath/usr/lib/swift-5.5/iphoneos',
  '$sdkToolchainRelativePath/usr/lib/swift-5.5/iphonesimulator',
  '$sdkToolchainRelativePath/usr/lib/swift-6.2/iphoneos',
  '$sdkToolchainRelativePath/usr/lib/swift-6.2/iphonesimulator',
];

/// Swift's platform registry needs the descriptors of the imported platform
/// and toolchain as well as their SDK and library subtrees.
@internal
const sdkIncludedFiles = <String>[
  'Developer/Platforms/iPhoneOS.platform/Info.plist',
  'Developer/Platforms/iPhoneSimulator.platform/Info.plist',
  'Developer/Toolchains/XcodeDefault.xctoolchain/Info.plist',
  sdkXcodeVersionFile,
];

/// Xcode's own `Contents/version.plist`: the source of the `DTXcode` /
/// `DTXcodeBuild` keys stamped into built Info.plists. SDKs installed
/// before it was kept simply omit those keys.
@internal
const sdkXcodeVersionFile = 'version.plist';

@internal
const sdkToolchainRelativePath =
    'Developer/Toolchains/XcodeDefault.xctoolchain';
@internal
const sdkSwiftResourcesRelativePath = '$sdkToolchainRelativePath/usr/lib/swift';
@internal
const sdkSwiftStaticResourcesRelativePath =
    '$sdkToolchainRelativePath/usr/lib/swift_static';

/// POSIX `st_mode` bits carried by every cpio entry.
@internal
const sdkFileTypeMask = 0xF000;
@internal
const sdkDirectoryFileType = 0x4000;
@internal
const sdkRegularFileType = 0x8000;
@internal
const sdkSymbolicLinkFileType = 0xA000;
@internal
const sdkAnyExecuteBit = 0x049; // u+x | g+x | o+x

@internal
const sdkJsonEncoder = JsonEncoder.withIndent('  ');

/// Records which host Swift toolchain the installed bundle was patched
/// against. The bundle's `swift/clang/include` headers and its Swift
/// resources are only valid for that one toolchain's module ABI: building
/// with a different `swift` fails with "this SDK is not supported by the
/// compiler ... Please select a toolchain which matches the SDK."
@internal
const hostToolchainStampName = 'xcross-host-toolchain.json';

/// The compiler-mismatch diagnostic Swift emits when the bundle was patched
/// against a different toolchain than the one now building.
@internal
const swiftSdkMismatchMarker = 'this SDK is not supported by the compiler';

@internal
String sdkFirstToolchainLine(String value) => value.split('\n').first.trim();
