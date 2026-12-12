// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/mach_o_code_signature.dart';
import 'package:xcross/src/shared/artifact/app_capabilities.dart';
import 'package:xcross/src/shared/artifact/app_entitlements.dart';
import 'package:xcross/src/shared/artifact/embedded_extension.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_assembler.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_resources.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_info_plist.dart';
import 'package:xcross/src/target/iphone/device/signed_bundle_preparer.dart';

import '../../apple/support/linkable_macho_fixture.dart';

import 'support/swift_builder_fixtures.dart';

void main() {
  late SwiftBuilderFixtureHarness harness;

  setUp(() {
    harness = SwiftBuilderFixtureHarness.create();
  });

  tearDown(() => harness.dispose());

  test(
    'synthesizes GENERATE_INFOPLIST_FILE keys, expands variables, copies iconPath, and writes XML Info.plist + PkgInfo',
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

      final plistXml = File(
        ctx.join(bundleDir, 'Info.plist'),
      ).readAsStringSync();
      expect(plistXml, startsWith('<?xml'));
      expect(plistXml, contains('<plist'));

      final reparsed =
          PropertyListSerialization.propertyListWithString(plistXml)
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
      final extXml = File(ctx.join(extDir, 'Info.plist')).readAsStringSync();
      expect(extXml, startsWith('<?xml'));
      expect(extXml, contains('<plist'));
      final extPlist =
          PropertyListSerialization.propertyListWithString(extXml)
              as Map<Object?, Object?>?;
      expect(extPlist, isNotNull);
    },
  );

  test(
    'emits XML Info.plist + XCross entitlement keys and round-trips through AppCapabilities, AppEntitlements, AppExtensionEntitlements, and SignedBundlePreparer',
    () async {
      final ctx = harness.paths;
      final fs = harness.host.fileSystem;
      final projectDir = ctx.join(harness.rootDir.path, 'signing-roundtrip');
      final bundleDir = ctx.join(projectDir, 'Demo.app');
      final extDir = ctx.join(bundleDir, 'PlugIns', 'DemoWidget.appex');
      Directory(extDir).createSync(recursive: true);

      final appEntitlementsFile = File(ctx.join(projectDir, 'App.entitlements'))
        ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>aps-environment</key>
  <string>development</string>
  <key>com.apple.security.application-groups</key>
  <array>
    <string>group.com.acme.demo</string>
  </array>
</dict>
</plist>
''');
      final extEntitlementsFile =
          File(ctx.join(projectDir, 'Widget.entitlements'))
            ..writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.application-groups</key>
  <array>
    <string>group.com.acme.demo</string>
  </array>
</dict>
</plist>
''');

      final iphone = harness.iphoneTarget();
      final sdkPath = harness.resolveSyncFixtureToolchain(iphone).sdkPath;
      final assembler = SwiftBundleAssembler(
        target: iphone,
        resources: SwiftBundleResources(
          fileSystem: fs,
          paths: ctx,
          log: harness.log,
        ),
        log: harness.log,
      );
      final appEntitlements = assembler.resolveEntitlements(
        projectRoot: projectDir,
        appName: 'Demo',
        explicitEntitlementsPath: appEntitlementsFile.path,
        allowSearchFallback: false,
      );
      final extEntitlements = assembler.resolveEntitlements(
        projectRoot: projectDir,
        appName: 'DemoWidget',
        explicitEntitlementsPath: extEntitlementsFile.path,
        allowSearchFallback: false,
        subject: 'DemoWidget',
      );

      final plistWriter = SwiftInfoPlist(
        target: iphone,
        fileSystem: fs,
        paths: ctx,
        log: harness.log,
      );
      await plistWriter.writeAppInfoPlist(
        bundleDir: bundleDir,
        bundleId: 'com.acme.demo',
        executableName: 'Demo',
        productName: 'Demo',
        minimumOsVersion: '16.0',
        sdkPath: sdkPath,
        buildSettings: const {'PRODUCT_NAME': 'Demo'},
        extraMetadata: appEntitlements.plistMetadata,
      );
      await plistWriter.writeAuxiliaryBundlePlist(
        bundleDir: extDir,
        packageType: 'XPC!',
        bundleId: 'com.acme.demo.widget',
        executableName: 'DemoWidget',
        productName: 'DemoWidget',
        minimumOsVersion: '16.0',
        sdkPath: sdkPath,
        buildSettings: const {'PRODUCT_NAME': 'DemoWidget'},
        extraMetadata: {
          if (extEntitlements.appGroups.isNotEmpty)
            AppExtensionEntitlements.appGroupsInfoKey:
                extEntitlements.appGroups,
        },
      );

      File(ctx.join(bundleDir, 'Demo')).writeAsBytesSync(linkableMachO());
      File(ctx.join(extDir, 'DemoWidget')).writeAsBytesSync(linkableMachO());

      await assembler.finalizeAppBundle(
        appPath: bundleDir,
        executableName: 'Demo',
        bundleId: 'com.acme.demo',
        sdkPath: sdkPath,
        bundleEntitlements: {
          bundleDir: appEntitlements.entitlements,
          extDir: extEntitlements.entitlements,
        },
      );

      expect(
        AppEntitlements(
          fileSystem: fs,
          paths: harness.host.paths,
        ).of(bundleDir),
        {
          'aps-environment': 'development',
          'com.apple.security.application-groups': ['group.com.acme.demo'],
        },
      );
      expect(
        AppCapabilities(
          fileSystem: fs,
          paths: harness.host.paths,
        ).of(bundleDir),
        containsAll(['APP_GROUPS', 'PUSH_NOTIFICATIONS']),
      );
      expect(
        AppExtensionEntitlements(
          fileSystem: fs,
          paths: harness.host.paths,
        ).appGroupsOf(extDir),
        ['group.com.acme.demo'],
      );
      expect(
        MachOCodeSignature.embeddedEntitlementsXml(
          File(ctx.join(extDir, 'DemoWidget')).readAsBytesSync(),
        ),
        contains('group.com.acme.demo'),
      );

      final preparer = SignedBundlePreparer(
        fileSystem: fs,
        paths: harness.host.paths,
      );
      final rewrittenExtensions = await preparer.rewriteExtensionIdentifiers(
        bundleDir,
        hostBundleId: 'com.acme.demo',
        signedHostBundleId: 'com.signed.demo',
      );
      expect(rewrittenExtensions.single.bundleId, 'com.signed.demo.widget');
      expect(rewrittenExtensions.single.appGroups, ['group.com.acme.demo']);
      await preparer.rewriteAppGroupId(bundleDir, 'group.com.signed.demo');
      await preparer.stripPrivateKeys(bundleDir);

      final preparedAppXml = File(
        ctx.join(bundleDir, 'Info.plist'),
      ).readAsStringSync();
      final preparedExtXml = File(
        ctx.join(extDir, 'Info.plist'),
      ).readAsStringSync();
      expect(preparedAppXml, isNot(contains(AppCapabilities.infoPlistKey)));
      expect(preparedAppXml, isNot(contains(AppEntitlements.infoPlistKey)));
      expect(preparedExtXml, contains('com.signed.demo.widget'));
    },
  );
}
