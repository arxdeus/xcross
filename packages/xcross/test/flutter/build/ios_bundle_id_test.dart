// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@TestOn('!windows')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/errors/build_error.dart';

import '../flutter_test_runtime.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('xcross_ios_bundle_id-');
  });

  tearDown(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  Future<void> writePlist(String cfBundleIdentifier) async {
    final dir = Directory(p.join(tmp.path, 'ios', 'Runner'));
    await dir.create(recursive: true);
    await File(p.join(dir.path, 'Info.plist')).writeAsString(
      '<?xml version="1.0"?>\n'
      '<plist version="1.0">\n'
      '<dict>\n'
      '\t<key>CFBundleIdentifier</key>\n'
      '\t<string>$cfBundleIdentifier</string>\n'
      '</dict>\n'
      '</plist>\n',
    );
  }

  Future<void> writePbxproj(String productBundleId) async {
    final dir = Directory(p.join(tmp.path, 'ios', 'Runner.xcodeproj'));
    await dir.create(recursive: true);
    await File(p.join(dir.path, 'project.pbxproj')).writeAsString('''
/* Begin XCBuildConfiguration section */
		97C146ED1CF9000F00755E36 /* Debug */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				PRODUCT_BUNDLE_IDENTIFIER = $productBundleId;
				PRODUCT_NAME = "\$(TARGET_NAME)";
			};
			name = Debug;
		};
/* End XCBuildConfiguration section */
''');
  }

  test('uses literal CFBundleIdentifier from Info.plist', () async {
    await writePlist('com.example.Literal');
    await writePbxproj('com.example.FromPbx');

    expect(
      testIPhoneRuntime().bundleIds.resolve(tmp.path),
      'com.example.Literal',
    );
  });

  test(
    r'reads PRODUCT_BUNDLE_IDENTIFIER from pbxproj when plist has $(VAR)',
    () async {
      await writePlist(r'$(PRODUCT_BUNDLE_IDENTIFIER)');
      await writePbxproj('com.example.FromPbx');

      expect(
        testIPhoneRuntime().bundleIds.resolve(tmp.path),
        'com.example.FromPbx',
      );
    },
  );

  test('reads PRODUCT_BUNDLE_IDENTIFIER when Info.plist is missing', () async {
    await writePbxproj('com.example.OnlyPbx');

    expect(
      testIPhoneRuntime().bundleIds.resolve(tmp.path),
      'com.example.OnlyPbx',
    );
  });

  test('strips optional quotes around PRODUCT_BUNDLE_IDENTIFIER', () async {
    await writePlist(r'$(PRODUCT_BUNDLE_IDENTIFIER)');
    final dir = Directory(p.join(tmp.path, 'ios', 'Runner.xcodeproj'));
    await dir.create(recursive: true);
    await File(
      p.join(dir.path, 'project.pbxproj'),
    ).writeAsString('PRODUCT_BUNDLE_IDENTIFIER = "com.example.Quoted";\n');

    expect(
      testIPhoneRuntime().bundleIds.resolve(tmp.path),
      'com.example.Quoted',
    );
  });

  test('throws when neither plist nor pbxproj yields a bundle id', () {
    expect(
      () => testIPhoneRuntime().bundleIds.resolve(tmp.path),
      throwsA(
        isA<XcrossBuildError>().having(
          (e) => e.message,
          'message',
          contains('Could not resolve iOS bundle identifier'),
        ),
      ),
    );
  });

  test(
    'prefers the application target over a share extension target',
    () async {
      await writePlist(r'$(PRODUCT_BUNDLE_IDENTIFIER)');
      final dir = Directory(p.join(tmp.path, 'ios', 'Runner.xcodeproj'));
      await dir.create(recursive: true);
      await File(p.join(dir.path, 'project.pbxproj')).writeAsString('''
{
	archiveVersion = 1;
	objects = {
		AA01 = {
			isa = PBXNativeTarget;
			buildConfigurationList = BB01;
			name = "Share Extension";
			productType = "com.apple.product-type.app-extension";
		};
		AA02 = {
			isa = PBXNativeTarget;
			buildConfigurationList = BB02;
			name = Runner;
			productType = "com.apple.product-type.application";
		};
		CC01 = {
			isa = XCBuildConfiguration;
			buildSettings = {
				PRODUCT_BUNDLE_IDENTIFIER = "com.example.Share-Extension";
			};
			name = Debug;
		};
		CC02 = {
			isa = XCBuildConfiguration;
			buildSettings = {
				PRODUCT_BUNDLE_IDENTIFIER = com.example.MainApp;
			};
			name = Debug;
		};
		BB01 = {
			isa = XCConfigurationList;
			buildConfigurations = (
				CC01,
			);
		};
		BB02 = {
			isa = XCConfigurationList;
			buildConfigurations = (
				CC02,
			);
		};
	};
	rootObject = DD01;
}
''');

      expect(
        testIPhoneRuntime().bundleIds.resolve(tmp.path),
        'com.example.MainApp',
      );
    },
  );

  test('uses the bundle id from the selected flavor configuration', () async {
    await writePlist(r'$(PRODUCT_BUNDLE_IDENTIFIER)');

    final dir = Directory(p.join(tmp.path, 'ios', 'Runner.xcodeproj'));
    await dir.create(recursive: true);

    await File(p.join(dir.path, 'project.pbxproj')).writeAsString('''
{
archiveVersion = 1;
objects = {
  PROJECT = {
    isa = PBXProject;
    targets = (
      APP,
    );
  };
  APP = {
    isa = PBXNativeTarget;
    buildConfigurationList = CONFIGS;
    name = Runner;
    productType = "com.apple.product-type.application";
  };
  CONFIGS = {
    isa = XCConfigurationList;
    buildConfigurations = (
      DEBUG,
      DEBUG_PROD,
    );
  };
  DEBUG = {
    isa = XCBuildConfiguration;
    buildSettings = {
      PRODUCT_BUNDLE_IDENTIFIER = com.example.Debug;
    };
    name = Debug;
  };
  DEBUG_PROD = {
    isa = XCBuildConfiguration;
    buildSettings = {
      PRODUCT_BUNDLE_IDENTIFIER = com.example.Prod;
    };
    name = "Debug-prod";
  };
};
rootObject = PROJECT;
}
''');

    expect(
      testIPhoneRuntime().bundleIds.resolve(tmp.path, flavor: 'prod'),
      'com.example.Prod',
    );
  });
}
