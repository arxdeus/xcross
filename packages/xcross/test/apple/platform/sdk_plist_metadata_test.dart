// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:darwin_sdk_kit/target/iphone/iphone_build_platform.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/platform/sdk_plist_metadata.dart';
import 'package:xcross/src/shared/apple/platform/xcode_build_metadata.dart';

import '../support/native_test_file_system.dart';

String _plist(Map<String, String> values) =>
    '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'
    '${values.entries.map((e) => '<key>${e.key}</key><string>${e.value}</string>').join()}'
    '</dict></plist>';

void main() {
  test('falls back to constants without SDK metadata', () {
    expect(const SdkPlistMetadata().keys(const IPhoneBuildPlatform()), {
      'CFBundleSupportedPlatforms': ['iPhoneOS'],
      'DTPlatformName': 'iphoneos',
      'DTSDKName': 'iphoneos$fallbackPlistSdkVersion',
      'DTPlatformVersion': fallbackPlistSdkVersion,
    });
  });

  test('loads DT keys from the SDK like Xcode', () {
    final root = Directory.systemTemp.createTempSync('sdk_plist');
    addTearDown(() => root.deleteSync(recursive: true));
    final paths = p.context;
    final sdk = paths.join(
      root.path,
      'Contents',
      'Developer',
      'Platforms',
      'iPhoneOS.platform',
      'Developer',
      'SDKs',
      'iPhoneOS26.5.sdk',
    );
    File(XcodeBuildMetadata.systemVersionPath(paths, sdk))
      ..createSync(recursive: true)
      ..writeAsStringSync(_plist({'ProductBuildVersion': '23F81a'}));
    File(XcodeBuildMetadata.xcodeVersionPath(paths, sdk))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        _plist({
          'CFBundleShortVersionString': '26.6',
          'ProductBuildVersion': '17F42',
        }),
      );
    final keys = SdkPlistMetadata.load(
      const NativeTestFileSystem(),
      paths,
      sdk,
    ).keys(const IPhoneBuildPlatform());
    final hostBuild = Platform.isMacOS
        ? (Process.runSync('/usr/bin/sw_vers', ['-buildVersion']).stdout
                  as String)
              .trim()
        : null;
    expect(keys, {
      'BuildMachineOSBuild': ?hostBuild,
      'CFBundleSupportedPlatforms': ['iPhoneOS'],
      'DTPlatformName': 'iphoneos',
      'DTSDKName': 'iphoneos26.5',
      'DTPlatformVersion': '26.5',
      'DTCompiler': XcodeBuildMetadata.compiler,
      'DTPlatformBuild': '23F81a',
      'DTSDKBuild': '23F81a',
      'DTXcode': '2660',
      'DTXcodeBuild': '17F42',
    });
  });

  test('ignores an unversioned SDK directory name', () {
    expect(SdkPlistMetadata.sdkNameOf(p.posix, '/s/iPhoneOS.sdk'), isNull);
    expect(
      SdkPlistMetadata.sdkNameOf(p.posix, '/s/iPhoneSimulator26.5.sdk'),
      'iphonesimulator26.5',
    );
  });
}
