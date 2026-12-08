// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/target/shared/ios_build_platform.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/platform/xcode_build_metadata.dart';
import 'package:xcross/src/shared/artifact/plist_xml.dart';
import 'package:xml/xml.dart';

/// SDK version stamped when the platform SDK is unknown.
@internal
const String fallbackPlistSdkVersion = '18.0';

/// The platform keys Xcode stamps into every built `Info.plist`
/// (`CFBundleSupportedPlatforms`, `DTPlatformName`, `DTSDKName`,
/// `DTPlatformVersion`) plus the SDK/Xcode provenance keys of
/// [XcodeBuildMetadata], shared by the Flutter and Compose front ends.
@internal
final class SdkPlistMetadata {
  const SdkPlistMetadata({this.sdkName, this.build});

  /// Reads the metadata of the platform SDK directory [sdkPath]
  /// (`iPhoneOS26.5.sdk`), whose name gives `DTSDKName`.
  factory SdkPlistMetadata.load(
    HostFileSystemInterface fileSystem,
    p.Context paths,
    String sdkPath,
  ) => SdkPlistMetadata(
    sdkName: sdkNameOf(paths, sdkPath),
    build: XcodeBuildMetadata.load(fileSystem, paths, sdkPath),
  );

  /// Lowercase SDK name with version (`iphoneos26.5`), or null when the
  /// directory name carries no version.
  static String? sdkNameOf(p.Context paths, String sdkPath) {
    final name = paths.basenameWithoutExtension(sdkPath).toLowerCase();
    return RegExp(r'^[a-z]+[0-9][0-9.]*$').hasMatch(name) ? name : null;
  }

  /// `DTSDKName`, e.g. `iphoneos26.5`; null means the fallback.
  final String? sdkName;
  final XcodeBuildMetadata? build;

  String selectedSdk(IosBuildPlatformInterface platform) =>
      sdkName ?? '${platform.sdkName}$fallbackPlistSdkVersion';

  /// `DTPlatformVersion`: the version part of [selectedSdk].
  String sdkVersion(IosBuildPlatformInterface platform) =>
      RegExp(r'[0-9].*$').firstMatch(selectedSdk(platform))?.group(0) ??
      fallbackPlistSdkVersion;

  /// Keys as plist values (strings, or a list of strings).
  Map<String, Object> keys(IosBuildPlatformInterface platform) => {
    'CFBundleSupportedPlatforms': [platform.platformName],
    'DTPlatformName': platform.sdkName,
    'DTSDKName': selectedSdk(platform),
    'DTPlatformVersion': sdkVersion(platform),
    ...?build?.strings(),
  };

  /// [keys] as plist XML elements.
  Map<String, XmlElement> xmlKeys(IosBuildPlatformInterface platform) => {
    for (final MapEntry(:key, :value) in keys(platform).entries)
      key: switch (value) {
        final List<String> list =>
          PlistXml.element('array')
            ..children.addAll([
              for (final item in list) PlistXml.element('string', item),
            ]),
        _ => PlistXml.element('string', '$value'),
      },
  };
}
