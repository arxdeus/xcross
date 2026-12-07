// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/compose/project/ios_app_config.dart';

import 'support/compose_platforms.dart';

void main() {
  late ComposeTestSession session;
  setUp(() {
    session = createComposeTestSession();
  });
  tearDown(() => session.dispose());
  group('IosAppConfig', () {
    test('parses assignments and expands known variables', () {
      final config = IosAppConfig.parse(r'''
TEAM_ID =
PRODUCT_NAME = KotlinProject
PRODUCT_BUNDLE_IDENTIFIER = org.example.KotlinProject$(TEAM_ID)
MARKETING_VERSION = 1.2
CURRENT_PROJECT_VERSION = 7
''');

      expect(config.productName, 'KotlinProject');
      expect(config.bundleId, 'org.example.KotlinProject');
      expect(config.marketingVersion, '1.2');
      expect(config.currentProjectVersion, '7');
    });

    test(r'expands an empty $() to nothing, as Xcode does', () {
      final config = IosAppConfig.parse(r'''
API = https:/$()/api.example.com
PRODUCT_BUNDLE_IDENTIFIER = org.example$().app
''');

      expect(config.bundleId, 'org.example.app');
      expect(config.buildSettings['API'], 'https://api.example.com');
    });

    test('ignores comments and conditional key suffixes', () {
      final config = IosAppConfig.parse(r'''
// comment
PRODUCT_NAME[sdk=iphoneos*] = Shared App
# another comment
PRODUCT_BUNDLE_IDENTIFIER = org.example.$(PRODUCT_NAME)
''');

      expect(config.productName, 'Shared App');
      expect(config.bundleId, 'org.example.Shared App');
    });

    test('expands variables recursively across multiple hops', () {
      final config = IosAppConfig.parse(r'''
ORG = org
DOMAIN = $(ORG).example
APP_SEGMENT = $(APP_NAME)
APP_NAME = DeepApp
PRODUCT_NAME = $(APP_NAME)
PRODUCT_BUNDLE_IDENTIFIER = $(DOMAIN).$(APP_SEGMENT)
''');

      expect(config.productName, 'DeepApp');
      expect(config.bundleId, 'org.example.DeepApp');
    });

    test('defaults missing product and version values', () {
      final config = IosAppConfig.parse(
        'PRODUCT_BUNDLE_IDENTIFIER = org.example.app',
      );

      expect(config.productName, 'Runner');
      expect(config.bundleId, 'org.example.app');
      expect(config.marketingVersion, '1.0');
      expect(config.currentProjectVersion, '1');
    });

    test(
      testOn: '!windows',
      'load returns null when Config.xcconfig is missing',
      () {
        final root = Directory.systemTemp.createTempSync('xcross_ios_config_');
        addTearDown(() => root.deleteSync(recursive: true));

        expect(
          IosAppConfigLoader(
            session.fixtureRunner.host.fileSystem,
          ).load(root.path),
          isNull,
        );
      },
    );

    test(
      testOn: '!windows',
      'load reads iosApp Configuration Config.xcconfig',
      () {
        final root = Directory.systemTemp.createTempSync('xcross_ios_config_');
        addTearDown(() => root.deleteSync(recursive: true));
        final configDir = Directory(
          p.join(root.path, 'iosApp', 'Configuration'),
        )..createSync(recursive: true);
        File(p.join(configDir.path, 'Config.xcconfig')).writeAsStringSync('''
PRODUCT_NAME = FromFile
PRODUCT_BUNDLE_IDENTIFIER = org.example.file
''');

        final config = IosAppConfigLoader(
          session.fixtureRunner.host.fileSystem,
        ).load(root.path);

        expect(config, isNotNull);
        expect(config!.productName, 'FromFile');
        expect(config.bundleId, 'org.example.file');
      },
    );

    test(r'expands ${VAR} and modifiers, and empty values count as unset', () {
      final config = IosAppConfig.parse(r'''
NAME = My App
PRODUCT_NAME = ${APP_NAME}
PRODUCT_BUNDLE_IDENTIFIER = org.$(NAME:rfc1034identifier)${TEAM_ID}
MARKETING_VERSION = $(UNSET)
''');

      expect(config.productName, '');
      expect(config.bundleId, 'org.My-App');
      expect(config.marketingVersion, '1.0');
      expect(config.undefinedBundleIdSettings, ['TEAM_ID']);
    });

    test(
      testOn: '!windows',
      'loadFrom layers the xcconfig under the app target settings',
      () {
        final root = Directory.systemTemp.createTempSync('xcross_ios_config_');
        addTearDown(() => root.deleteSync(recursive: true));
        final app = p.join(root.path, 'iosApp');
        Directory(p.join(app, 'Configuration')).createSync(recursive: true);
        File(
          p.join(app, 'Configuration', 'Config.xcconfig'),
        ).writeAsStringSync('BUNDLE_ID = org.example\nMARKETING_VERSION = 2\n');
        Directory(p.join(app, 'iosApp.xcodeproj')).createSync();
        File(
          p.join(app, 'iosApp.xcodeproj', 'project.pbxproj'),
        ).writeAsStringSync(_pbxproj);
        final loader = IosAppConfigLoader(
          session.fixtureRunner.host.fileSystem,
        );

        final debug = loader.loadFrom(app)!;
        final release = loader.loadFrom(app, configuration: 'Release')!;

        expect(debug.productName, 'iosApp');
        expect(debug.bundleId, 'org.example.debug');
        expect(release.bundleId, 'org.example');
        expect(debug.marketingVersion, '2');
        expect(debug.buildSettings['TARGETED_DEVICE_FAMILY'], '1,2');
        expect(debug.infoPlistPath, p.join(app, 'iosApp', 'Info.plist'));
      },
    );

    test('built-in settings are not undefined and rfc1034 maps dots', () {
      final config = IosAppConfig.parse(r'''
PRODUCT_BUNDLE_IDENTIFIER = org.$(PRODUCT_NAME:rfc1034identifier).$(CONFIGURATION)$(TEAM)
PRODUCT_NAME = My.App_x
''');

      expect(config.bundleId, 'org.My-App-x.');
      expect(config.undefinedBundleIdSettings, ['TEAM']);
    });

    test(
      testOn: '!windows',
      'loadFrom layers settings in Xcode order with inherited at each step',
      () {
        final root = Directory.systemTemp.createTempSync('xcross_ios_layers_');
        addTearDown(() => root.deleteSync(recursive: true));
        final app = p.join(root.path, 'iosApp');
        Directory(p.join(app, 'Configuration')).createSync(recursive: true);
        File(p.join(app, 'Project.xcconfig')).writeAsStringSync(
          'FLAGS = a\nPRODUCT_BUNDLE_IDENTIFIER = org.project.xcconfig\n',
        );
        File(p.join(app, 'Configuration', 'Config.xcconfig')).writeAsStringSync(
          r'FLAGS = $(inherited) c'
          '\nPRODUCT_BUNDLE_IDENTIFIER = org.target.xcconfig\n',
        );
        Directory(p.join(app, 'iosApp.xcodeproj')).createSync();
        File(
          p.join(app, 'iosApp.xcodeproj', 'project.pbxproj'),
        ).writeAsStringSync(_layeredPbxproj);

        final config = IosAppConfigLoader(
          session.fixtureRunner.host.fileSystem,
        ).loadFrom(app, configuration: 'Release')!;

        expect(config.bundleId, 'org.target.xcconfig');
        expect(config.buildSettings['FLAGS'], 'a b c d');
        expect(config.configuration, 'Release');
        expect(config.undefinedBundleIdSettings, isEmpty);
        expect(config.infoPlistPath, isNull);
        expect(config.productName, 'App');
      },
    );

    test(
      testOn: '!windows',
      'falls back to the declared configuration and defaults PRODUCT_NAME to the target',
      () {
        final root = Directory.systemTemp.createTempSync('xcross_ios_debug_');
        addTearDown(() => root.deleteSync(recursive: true));
        final app = p.join(root.path, 'iosApp');
        Directory(p.join(app, 'iosApp.xcodeproj')).createSync(recursive: true);
        File(
          p.join(app, 'iosApp.xcodeproj', 'project.pbxproj'),
        ).writeAsStringSync(_debugOnlyPbxproj);

        final config = IosAppConfigLoader(
          session.fixtureRunner.host.fileSystem,
        ).loadFrom(app, configuration: 'Release')!;

        expect(config.configuration, 'Debug');
        expect(config.buildSettings['CONFIGURATION'], 'Debug');
        expect(config.productName, 'iosApp');
        expect(config.bundleId, 'org.example.iosApp');
        expect(config.undefinedBundleIdSettings, isEmpty);
      },
    );

    test(
      testOn: '!windows',
      'reads the SwiftUI example app project',
      () {
        final app = p.join(
          '..',
          '..',
          'examples',
          'kmp_swiftui_xcodeproj_example',
          'iosApp',
        );
        final config = IosAppConfigLoader(
          session.fixtureRunner.host.fileSystem,
        ).loadFrom(app)!;

        expect(config.bundleId, isEmpty);
        expect(config.productName, isEmpty);
        expect(config.undefinedBundleIdSettings, contains('BUNDLE_ID'));
        expect(config.infoPlistPath, endsWith('iosApp/iosApp/Info.plist'));
      },
      skip:
          Directory(
            '../../examples/kmp_swiftui_xcodeproj_example/iosApp',
          ).existsSync()
          ? false
          : 'example not checked out',
    );
  });
}

const _pbxproj = r'''
// !$*UTF8*$!
{
	archiveVersion = 1;
	objectVersion = 56;
	objects = {
		P1 = {isa = PBXProject; buildConfigurationList = PL; targets = (T1);};
		PL = {isa = XCConfigurationList; buildConfigurations = (PD, PR);};
		PD = {isa = XCBuildConfiguration; name = Debug; buildSettings = {TARGETED_DEVICE_FAMILY = "1,2";};};
		PR = {isa = XCBuildConfiguration; name = Release; buildSettings = {TARGETED_DEVICE_FAMILY = "1,2";};};
		T1 = {isa = PBXNativeTarget; name = iosApp; productType = "com.apple.product-type.application"; buildConfigurationList = TL;};
		TL = {isa = XCConfigurationList; buildConfigurations = (TD, TR);};
		TD = {isa = XCBuildConfiguration; name = Debug; buildSettings = {INFOPLIST_FILE = iosApp/Info.plist; PRODUCT_BUNDLE_IDENTIFIER = "${BUNDLE_ID}.debug";};};
		TR = {isa = XCBuildConfiguration; name = Release; buildSettings = {INFOPLIST_FILE = iosApp/Info.plist; PRODUCT_BUNDLE_IDENTIFIER = "$(BUNDLE_ID)";};};
	};
	rootObject = P1;
}
''';

const _debugOnlyPbxproj = r'''
// !$*UTF8*$!
{
	archiveVersion = 1;
	objectVersion = 56;
	objects = {
		P1 = {isa = PBXProject; buildConfigurationList = PL; targets = (T1);};
		PL = {isa = XCConfigurationList; buildConfigurations = (PD);};
		PD = {isa = XCBuildConfiguration; name = Debug; buildSettings = {SDKROOT = iphoneos;};};
		T1 = {isa = PBXNativeTarget; name = iosApp; productType = "com.apple.product-type.application"; buildConfigurationList = TL;};
		TL = {isa = XCConfigurationList; buildConfigurations = (TD);};
		TD = {isa = XCBuildConfiguration; name = Debug; buildSettings = {PRODUCT_BUNDLE_IDENTIFIER = "org.example.$(PRODUCT_NAME:rfc1034identifier)";};};
	};
	rootObject = P1;
}
''';

const _layeredPbxproj = r'''
// !$*UTF8*$!
{
	archiveVersion = 1;
	objectVersion = 56;
	objects = {
		P1 = {isa = PBXProject; buildConfigurationList = PL; targets = (T1); mainGroup = G;};
		G = {isa = PBXGroup; children = (FP, FT); sourceTree = "<group>";};
		FP = {isa = PBXFileReference; path = Project.xcconfig; sourceTree = "<group>";};
		FT = {isa = PBXFileReference; path = Configuration/Config.xcconfig; sourceTree = "<group>";};
		PL = {isa = XCConfigurationList; buildConfigurations = (PR);};
		PR = {isa = XCBuildConfiguration; name = Release; baseConfigurationReference = FP; buildSettings = {FLAGS = "$(inherited) b"; PRODUCT_BUNDLE_IDENTIFIER = org.project.pbx;};};
		T1 = {isa = PBXNativeTarget; name = App; productType = "com.apple.product-type.application"; buildConfigurationList = TL;};
		TL = {isa = XCConfigurationList; buildConfigurations = (TR);};
		TR = {isa = XCBuildConfiguration; name = Release; baseConfigurationReference = FT; buildSettings = {FLAGS = "$(inherited) d"; INFOPLIST_FILE = "$(MISSING)/Info.plist";};};
	};
	rootObject = P1;
}
''';
