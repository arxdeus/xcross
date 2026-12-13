// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:meta/meta.dart';
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_bundle_resources.dart';

import 'support/swift_builder_fixtures.dart';

void main() {
  late SwiftBuilderFixtureHarness harness;

  setUp(() {
    harness = SwiftBuilderFixtureHarness.create();
  });

  tearDown(() => harness.dispose());

  test(
    'compiles .xcassets, .xcstrings, LaunchScreen storyboard, localized .lproj, and warns on unsupported Xcode resources',
    () async {
      final ctx = harness.paths;
      final resRoot = ctx.join(harness.rootDir.path, 'Resources');
      final xcassets = ctx.join(resRoot, 'Assets.xcassets');
      final appIconSet = ctx.join(xcassets, 'AppIcon.appiconset');
      Directory(appIconSet).createSync(recursive: true);

      final iconImage = img.Image(width: 1024, height: 1024);
      img.fill(iconImage, color: img.ColorRgb8(20, 120, 220));
      File(
        ctx.join(appIconSet, 'icon_1024.png'),
      ).writeAsBytesSync(img.encodePng(iconImage));
      File(ctx.join(appIconSet, 'Contents.json')).writeAsStringSync(
        jsonEncode({
          'images': [
            {
              'filename': 'icon_1024.png',
              'idiom': 'universal',
              'platform': 'ios',
              'size': '1024x1024',
            },
          ],
          'info': {'author': 'xcode', 'version': 1},
        }),
      );
      File(ctx.join(xcassets, 'Contents.json')).writeAsStringSync(
        jsonEncode({
          'info': {'author': 'xcode', 'version': 1},
        }),
      );

      final xcstrings = ctx.join(resRoot, 'Localizable.xcstrings');
      File(xcstrings).writeAsStringSync(
        jsonEncode({
          'sourceLanguage': 'en',
          'version': '1.0',
          'strings': {
            'hello': {
              'localizations': {
                'en': {
                  'stringUnit': {'state': 'translated', 'value': 'Hello'},
                },
                'fr': {
                  'stringUnit': {'state': 'translated', 'value': 'Bonjour'},
                },
              },
            },
          },
        }),
      );

      final launchStoryboard = ctx.join(resRoot, 'LaunchScreen.storyboard');
      File(launchStoryboard).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<document type="com.apple.InterfaceBuilder3.CocoaTouch.Storyboard.XIB" version="3.0" initialViewController="VC1">
  <scenes>
    <scene sceneID="S1">
      <objects>
        <viewController id="VC1" sceneMemberID="viewController">
          <view key="view" id="V1">
            <color key="backgroundColor" white="1" alpha="1" colorSpace="calibratedWhite"/>
          </view>
        </viewController>
      </objects>
    </scene>
  </scenes>
</document>
''');

      final mainStoryboard = ctx.join(resRoot, 'Main.storyboard');
      File(mainStoryboard).writeAsStringSync('<document/>');
      final metalFile = ctx.join(resRoot, 'Shaders.metal');
      File(metalFile).writeAsStringSync('kernel void k() {}\n');
      final modelDir = ctx.join(resRoot, 'Data.xcdatamodeld');
      Directory(modelDir).createSync(recursive: true);

      final enStrings = ctx.join(resRoot, 'en.lproj', 'Extra.strings');
      File(enStrings)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('"key" = "value";\n');

      final xibFile = ctx.join(resRoot, 'Sample.xib');
      File(xibFile).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<document type="com.apple.InterfaceBuilder3.CocoaTouch.XIB" version="3.0" toolsVersion="21507" targetRuntime="iOS.CocoaTouch" propertyAccessControl="none" useAutolayout="YES" useTraitCollections="YES" colorMatched="YES">
  <device id="retina5_5" orientation="portrait" appearance="light"/>
  <dependencies>
    <deployment identifier="iOS"/>
    <plugIn identifier="com.apple.InterfaceBuilder.IBCocoaTouchPlugin" version="21505"/>
    <capability name="documents saved in the Xcode 8 format" minToolsVersion="8.0"/>
  </dependencies>
  <objects>
    <placeholder placeholderIdentifier="IBFilesOwner" id="-1" userLabel="File's Owner"/>
    <view opaque="NO" clipsSubviews="YES" clearsContextBeforeDrawing="NO" contentMode="scaleToFill" translatesAutoresizingMaskIntoConstraints="NO" id="v1">
      <rect key="frame" x="0.0" y="0.0" width="100" height="100"/>
      <color key="backgroundColor" white="1" alpha="1" colorSpace="custom" customColorSpace="genericGamma22GrayColorSpace"/>
    </view>
    <placeholder placeholderIdentifier="IBFirstResponder" id="-2" customClass="UIResponder"/>
  </objects>
</document>
''');

      final extraData = ctx.join(harness.rootDir.path, 'config.json');
      File(extraData).writeAsStringSync('{"ok":true}');

      final bundleDir = ctx.join(harness.rootDir.path, 'Out.app');
      final compiler = SwiftBundleResources(
        fileSystem: harness.host.fileSystem,
        paths: ctx,
        log: harness.log,
      );

      final result = await compiler.compileAndStage(
        resourcePaths: [
          xcassets,
          xcstrings,
          xibFile,
          launchStoryboard,
          mainStoryboard,
          metalFile,
          modelDir,
          enStrings,
        ],
        bundleDir: bundleDir,
        moduleName: 'MyApp',
        minimumOsVersion: '16.0',
        appIconName: 'AppIcon',
        launchStoryboardName: 'LaunchScreen',
        projectRoot: harness.rootDir.path,
        verbatimResources: ['config.json'],
      );

      expect(result.assetCatalogResult?.storyboardCompiled, isTrue);
      expect(File(ctx.join(bundleDir, 'Assets.car')).existsSync(), isTrue);
      expect(
        Directory(ctx.join(bundleDir, 'LaunchScreen.storyboardc')).existsSync(),
        isTrue,
      );
      expect(
        File(
          ctx.join(bundleDir, 'en.lproj', 'Localizable.strings'),
        ).existsSync(),
        isTrue,
      );
      expect(
        File(
          ctx.join(bundleDir, 'fr.lproj', 'Localizable.strings'),
        ).existsSync(),
        isTrue,
      );
      expect(
        File(ctx.join(bundleDir, 'en.lproj', 'Extra.strings')).existsSync(),
        isTrue,
      );
      expect(File(ctx.join(bundleDir, 'Sample.nib')).existsSync(), isTrue);
      expect(
        File(
          ctx.join(bundleDir, 'Sample.nib'),
        ).readAsBytesSync().sublist(0, 10),
        utf8.encode('NIBArchive'),
      );
      expect(File(ctx.join(bundleDir, 'config.json')).existsSync(), isTrue);

      final warnings = harness.logOutput.stderrLines.join('\n');
      expect(warnings, contains('Shaders.metal'));
      expect(warnings, contains('Data.xcdatamodeld'));
      expect(warnings, contains('Main.storyboard'));
    },
  );

  test(
    'compileNestedResourceBundle compiles xcassets and xcstrings inside SwiftPM .bundle',
    () async {
      final ctx = harness.paths;
      final bundleDir = ctx.join(harness.rootDir.path, 'MyPkg_MyTarget.bundle');
      final nestedCatalog = ctx.join(bundleDir, 'Media.xcassets');
      Directory(nestedCatalog).createSync(recursive: true);
      File(ctx.join(nestedCatalog, 'Contents.json')).writeAsStringSync(
        jsonEncode({
          'info': {'author': 'xcode', 'version': 1},
        }),
      );
      final colorSet = ctx.join(nestedCatalog, 'Brand.colorset');
      Directory(colorSet).createSync(recursive: true);
      File(ctx.join(colorSet, 'Contents.json')).writeAsStringSync(
        jsonEncode({
          'colors': [
            {
              'color': {
                'color-space': 'srgb',
                'components': {
                  'alpha': '1.000',
                  'blue': '1.000',
                  'green': '0.500',
                  'red': '0.000',
                },
              },
              'idiom': 'universal',
            },
          ],
          'info': {'author': 'xcode', 'version': 1},
        }),
      );

      final nestedStrings = ctx.join(bundleDir, 'Localizable.xcstrings');
      File(nestedStrings).writeAsStringSync(
        jsonEncode({
          'sourceLanguage': 'en',
          'version': '1.0',
          'strings': {
            'btn': {
              'localizations': {
                'en': {
                  'stringUnit': {'state': 'translated', 'value': 'Tap'},
                },
              },
            },
          },
        }),
      );

      final resources = SwiftBundleResources(
        fileSystem: harness.host.fileSystem,
        paths: ctx,
        log: harness.log,
      );
      await resources.compileNestedResourceBundle(
        bundleDir,
        moduleName: 'MyTarget',
        minimumOsVersion: '16.0',
      );

      expect(File(ctx.join(bundleDir, 'Assets.car')).existsSync(), isTrue);
      expect(Directory(nestedCatalog).existsSync(), isFalse);
      expect(
        File(
          ctx.join(bundleDir, 'en.lproj', 'Localizable.strings'),
        ).existsSync(),
        isTrue,
      );
      expect(File(nestedStrings).existsSync(), isFalse);
    },
  );

  test(
    'converts XML and UTF-8 BOM plist resources to binary plist without stdout noise',
    () async {
      final ctx = harness.paths;
      final srcDir = ctx.join(harness.rootDir.path, 'plist-res-src');
      final outBundle = ctx.join(harness.rootDir.path, 'plist-res.app');
      Directory(srcDir).createSync(recursive: true);
      Directory(outBundle).createSync(recursive: true);

      final xmlPlist = File(ctx.join(srcDir, 'Config.plist'));
      xmlPlist.writeAsBytesSync([
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Greeting</key>
  <string>Hello</string>
</dict>
</plist>
'''),
      ]);

      final invalidPlist = File(ctx.join(srcDir, 'Broken.plist'))
        ..writeAsStringSync('not valid xml or binary plist');

      final resources = SwiftBundleResources(
        fileSystem: harness.host.fileSystem,
        paths: ctx,
        log: harness.log,
      );

      final printed = <String>[];
      await runZoned(
        () => resources.compileAndStage(
          bundleDir: outBundle,
          moduleName: 'MyApp',
          minimumOsVersion: '16.0',
          resourcePaths: [xmlPlist.path, invalidPlist.path],
        ),
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, line) => printed.add(line),
        ),
      );

      expect(printed, isEmpty);
      final compiledBytes = File(
        ctx.join(outBundle, 'Config.plist'),
      ).readAsBytesSync();
      expect(compiledBytes.sublist(0, 8), 'bplist00'.codeUnits);
      final reparsed =
          PropertyListSerialization.propertyListWithData(
                ByteData.sublistView(compiledBytes),
              )
              as Map<Object?, Object?>;
      expect(reparsed['Greeting'], 'Hello');

      // Broken plist still copies verbatim without leaking stack traces.
      expect(
        File(ctx.join(outBundle, 'Broken.plist')).readAsStringSync(),
        'not valid xml or binary plist',
      );
    },
  );
}
