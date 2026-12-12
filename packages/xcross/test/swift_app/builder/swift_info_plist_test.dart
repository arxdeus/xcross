// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_info_plist.dart';

import 'support/swift_builder_fixtures.dart';

void main() {
  late SwiftBuilderFixtureHarness harness;

  setUp(() {
    harness = SwiftBuilderFixtureHarness.create();
  });

  tearDown(() => harness.dispose());

  test(
    'synthesizes GENERATE_INFOPLIST_FILE keys, expands variables, copies iconPath, and writes binary Info.plist + PkgInfo',
    () async {
      final ctx = harness.paths;
      final bundleDir = ctx.join(harness.rootDir.path, 'MyDemo.app');
      final iconSrc = ctx.join(harness.rootDir.path, 'AppIcon.png');
      final iconImg = img.Image(width: 120, height: 120);
      img.fill(iconImg, color: img.ColorRgb8(0, 128, 255));
      File(iconSrc).writeAsBytesSync(img.encodePng(iconImg));

      final iphone = harness.iphoneTarget();
      final plistWriter = SwiftInfoPlist(
        fileSystem: harness.host.fileSystem,
        paths: ctx,
        target: iphone,
        log: harness.log,
      );

      final generatedKeys = plistWriter.synthesizeGeneratedKeys({
        'INFOPLIST_KEY_CFBundleDisplayName': 'Demo Display',
        'INFOPLIST_KEY_UIApplicationSceneManifest_Generation': 'YES',
        'INFOPLIST_KEY_UILaunchScreen_Generation': 'YES',
        'INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone':
            'UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft',
        'INFOPLIST_KEY_NSLocationWhenInUseUsageDescription':
            r'Needed by $(PRODUCT_NAME)',
      });

      final settings = <String, String>{
        'PRODUCT_NAME': 'MyDemo',
        'EXECUTABLE_NAME': 'MyDemo',
        'TARGETED_DEVICE_FAMILY': '1',
      };

      final resolved = await plistWriter.writeAppInfoPlist(
        bundleDir: bundleDir,
        bundleId: 'com.acme.mydemo',
        executableName: 'MyDemo',
        productName: 'MyDemo',
        minimumOsVersion: '17.0',
        sdkPath: harness.resolveSyncFixtureToolchain(iphone).sdkPath,
        buildSettings: settings,
        generatedKeys: generatedKeys,
        sourcePlist: {
          'CFBundleURLTypes': [
            {'CFBundleURLName': r'$(PRODUCT_NAME)'},
          ],
        },
        iconPath: iconSrc,
      );

      expect(resolved['CFBundleDisplayName'], 'Demo Display');
      expect(resolved['CFBundleIdentifier'], 'com.acme.mydemo');
      expect(resolved['CFBundleIconFile'], 'AppIcon.png');
      expect(
        resolved['NSLocationWhenInUseUsageDescription'],
        'Needed by MyDemo',
      );
      expect(resolved['UILaunchScreen'], isA<Map<Object?, Object?>>());
      expect(
        resolved['UIApplicationSceneManifest'],
        isA<Map<Object?, Object?>>(),
      );
      expect(resolved['UIRequiredDeviceCapabilities'], contains('arm64'));
      expect(File(ctx.join(bundleDir, 'AppIcon.png')).existsSync(), isTrue);

      final plistBytes = File(
        ctx.join(bundleDir, 'Info.plist'),
      ).readAsBytesSync();
      expect(plistBytes.sublist(0, 8), 'bplist00'.codeUnits);

      final reparsed =
          PropertyListSerialization.propertyListWithData(
                ByteData.sublistView(plistBytes),
              )
              as Map<Object?, Object?>?;
      expect(reparsed!['CFBundleExecutable'], 'MyDemo');
      expect(reparsed['CFBundlePackageType'], 'APPL');
      expect(
        File(ctx.join(bundleDir, 'PkgInfo')).readAsStringSync(),
        'APPL????',
      );
    },
  );

  test(
    'omits arm64 UIRequiredDeviceCapabilities on simulator and writes auxiliary extension plist cleanly',
    () async {
      final ctx = harness.paths;
      final sim = harness.simulatorTarget();
      final plistWriter = SwiftInfoPlist(
        fileSystem: harness.host.fileSystem,
        paths: ctx,
        target: sim,
        log: harness.log,
      );

      final simApp = ctx.join(harness.rootDir.path, 'SimApp.app');
      final appDict = await plistWriter.writeAppInfoPlist(
        bundleDir: simApp,
        bundleId: 'com.example.simapp',
        executableName: 'SimApp',
        productName: 'SimApp',
        minimumOsVersion: '16.0',
        sdkPath: harness.resolveSyncFixtureToolchain(sim).sdkPath,
        buildSettings: const {'PRODUCT_NAME': 'SimApp'},
        includeDefaultLaunchScreen: true,
      );
      expect(appDict['UIRequiredDeviceCapabilities'], isNull);
      expect(appDict['UILaunchScreen'], isA<Map<Object?, Object?>>());

      final extDir = ctx.join(harness.rootDir.path, 'WidgetExt.appex');
      final extDict = await plistWriter.writeAuxiliaryBundlePlist(
        bundleDir: extDir,
        packageType: 'XPC!',
        bundleId: 'com.example.simapp.widget',
        executableName: 'WidgetExt',
        productName: 'WidgetExt',
        minimumOsVersion: '16.0',
        sdkPath: harness.resolveSyncFixtureToolchain(sim).sdkPath,
        buildSettings: const {'PRODUCT_NAME': 'WidgetExt'},
        sourcePlist: const {
          'NSExtension': {
            'NSExtensionPointIdentifier': 'com.apple.widgetkit-extension',
            'NSExtensionPrincipalClass': r'$(PRODUCT_NAME).Provider',
          },
        },
      );
      expect(extDict['CFBundlePackageType'], 'XPC!');
      expect(
        (extDict['NSExtension']!
            as Map<Object?, Object?>)['NSExtensionPrincipalClass'],
        'WidgetExt.Provider',
      );
      final extBytes = File(ctx.join(extDir, 'Info.plist')).readAsBytesSync();
      expect(extBytes.sublist(0, 8), 'bplist00'.codeUnits);
    },
  );
}
