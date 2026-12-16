// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/apple/build_settings/xcconfig.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_pipeline.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/flutter/build/flutter_pack_operation.dart';
import 'package:xcross/src/shared/flutter/build/flutter_packer.dart';
import 'package:xcross/src/shared/flutter/build/ios_bundle_versions.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/flutter/flutter_bundle_assembler.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/flutter/models/pubspec_info.dart';
import 'package:xcross/src/shared/flutter/project/ios_bundle_versions_resolver.dart';

import '../flutter_test_log.dart';
import '../flutter_test_runtime.dart';

void main() {
  IosBundleVersions decide({
    String? flag,
    String? flagNumber,
    String? pubspec,
    String? xcconfig,
    String? xcconfigNumber,
    String? project,
    String? projectNumber,
  }) {
    final info = PubspecInfo(
      name: 'app',
      usesMaterialDesign: false,
      version: pubspec,
    );
    return IosBundleVersionsResolver.decide(
      buildName: flag,
      buildNumber: flagNumber,
      pubspecBuildName: info.buildName,
      pubspecBuildNumber: info.buildNumber,
      xcconfigBuildName: xcconfig,
      xcconfigBuildNumber: xcconfigNumber,
      projectBuildName: project,
      projectBuildNumber: projectNumber,
    );
  }

  Future<void> writePbxproj(Directory project, String contents) async {
    final dir = Directory(p.join(project.path, 'ios', 'Runner.xcodeproj'))
      ..createSync(recursive: true);
    await File(p.join(dir.path, 'project.pbxproj')).writeAsString(contents);
  }

  test('pubspec wins over a stale xcconfig and project settings', () {
    final versions = decide(
      pubspec: '1.0.7+7',
      xcconfig: '1.0.6',
      xcconfigNumber: '6',
      project: '9.9.9',
      projectNumber: '99',
    );
    expect(versions.toString(), '1.0.7 (7)');
    expect(versions.shortVersionSource, VersionSource.pubspec);
    expect(versions.bundleVersionSource, VersionSource.pubspec);
  });

  test('flags win over everything', () {
    final versions = decide(
      flag: '2.0.0',
      flagNumber: '42',
      pubspec: '1.0.7+7',
      xcconfig: '1.0.6',
      xcconfigNumber: '6',
    );
    expect(versions.toString(), '2.0.0 (42)');
    expect(versions.shortVersionSource, VersionSource.flag);
    expect(versions.bundleVersionSource, VersionSource.flag);
  });

  test('without a pubspec version: xcconfig, project file, default', () {
    expect(
      decide(xcconfig: '1.0.6', xcconfigNumber: '6').toString(),
      '1.0.6 (6)',
    );
    expect(
      decide(project: '2.4.1', projectNumber: '37').toString(),
      '2.4.1 (37)',
    );
    final fallback = decide();
    expect(fallback.toString(), '1.0.0 (1)');
    expect(fallback.shortVersionSource, VersionSource.fallback);
    expect(fallback.bundleVersionSource, VersionSource.fallback);
  });

  test('name and number are resolved independently', () {
    final versions = decide(pubspec: '1.2.3', xcconfigNumber: '6');
    expect(versions.toString(), '1.2.3 (6)');
    expect(versions.shortVersionSource, VersionSource.pubspec);
    expect(versions.bundleVersionSource, VersionSource.xcconfig);
  });

  test('an invalid pubspec version and unresolved values fall through', () {
    final versions = decide(
      pubspec: 'not-a-version',
      xcconfig: r'$(FLUTTER_BUILD_NAME)',
      project: '3.0.0',
      projectNumber: '30',
    );
    expect(versions.toString(), '3.0.0 (30)');
    expect(versions.shortVersionSource, VersionSource.projectFile);
    expect(versions.bundleVersionSource, VersionSource.projectFile);
  });

  test('describe names each version source', () {
    expect(
      decide(pubspec: '1.0.7+7').describe(),
      '1.0.7 (7) · name: pubspec.yaml · number: pubspec.yaml',
    );
    expect(
      decide(flag: '2.0.0', xcconfigNumber: '6').describe(),
      '2.0.0 (6) · name: --build-name · number: xcconfig',
    );
  });

  test(
    testOn: '!windows',
    'stale Generated.xcconfig: plist gets the pubspec version for both '
    'template spellings and derived xcconfig variables',
    () async {
      final project = await Directory.systemTemp.createTemp('xcross-ver-');
      addTearDown(() => project.delete(recursive: true));
      File(
        p.join(project.path, 'pubspec.yaml'),
      ).writeAsStringSync('name: example\nversion: 1.0.7+7\n');
      final flutter = Directory(p.join(project.path, 'ios', 'Flutter'))
        ..createSync(recursive: true);
      File(
        p.join(flutter.path, 'Generated.xcconfig'),
      ).writeAsStringSync('FLUTTER_BUILD_NAME=1.0.6\nFLUTTER_BUILD_NUMBER=6\n');
      File(p.join(flutter.path, 'Debug.xcconfig')).writeAsStringSync(
        '#include "Generated.xcconfig"\n'
        r'DISPLAY_VERSION = v$(FLUTTER_BUILD_NAME) ($(FLUTTER_BUILD_NUMBER))'
        '\n'
        r'MARKETING_ALIAS = $(MARKETING_VERSION)+$(CURRENT_PROJECT_VERSION)'
        '\n',
      );
      final runtime = testIPhoneRuntime();
      final packer = FlutterPacker(
        runtime: runtime,
        projectRoot: project.path,
        bundleId: 'com.example.app',
        options: const FlutterBuildOptions(),
      );
      expect(packer.request.versions.toString(), '1.0.7 (7)');
      expect(packer.request.versions.shortVersionSource, VersionSource.pubspec);
      expect(
        packer.request.versions.bundleVersionSource,
        VersionSource.pubspec,
      );

      final subs = await FlutterBundleAssembler(
        FlutterBuildContext(request: packer.request, flutterRoot: '/flutter'),
      ).buildSubstitutionMap();
      expect(subs['DISPLAY_VERSION'], 'v1.0.7 (7)');
      expect(subs['MARKETING_ALIAS'], '1.0.7+7');

      final pipeline = InfoPlistPipeline(
        fileSystem: runtime.host.fileSystem,
        paths: runtime.host.paths.context,
      );
      final plist = pipeline.resolve(
        source: InfoPlistPipeline.parse(r'''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleShortVersionString</key>
  <string>$(FLUTTER_BUILD_NAME)</string>
  <key>CFBundleVersion</key>
  <string>$(FLUTTER_BUILD_NUMBER)</string>
  <key>MarketingCopy</key>
  <string>$(MARKETING_VERSION)</string>
  <key>ProjectVersionCopy</key>
  <string>$(CURRENT_PROJECT_VERSION)</string>
  <key>DisplayVersion</key>
  <string>$(DISPLAY_VERSION)</string>
</dict>
</plist>
'''),
        context: InfoPlistContext(
          bundleId: 'com.example.app',
          minimumOsVersion: '13.0',
          marketingVersion: packer.request.versions.shortVersion,
          bundleVersion: packer.request.versions.bundleVersion,
          expand: (value) => expandBuildSettings(value, subs),
        ),
        contributor: const FlutterInfoPlistContributor(
          vmServiceDiscovery: false,
        ),
      );

      expect(plist['CFBundleShortVersionString'], '1.0.7');
      expect(plist['CFBundleVersion'], '7');
      expect(plist['MarketingCopy'], '1.0.7');
      expect(plist['ProjectVersionCopy'], '7');
      expect(plist['DisplayVersion'], 'v1.0.7 (7)');
      expect(InfoPlistPipeline.serialize(plist), isNot(contains('1.0.6')));
    },
  );

  test(
    testOn: '!windows',
    'explicit MARKETING_VERSION in xcconfig wins over stale Generated.xcconfig '
    'and ignores empty or unresolved companion keys',
    () async {
      final project = await Directory.systemTemp.createTemp('xcross-xcc-prec-');
      addTearDown(() => project.delete(recursive: true));
      File(
        p.join(project.path, 'pubspec.yaml'),
      ).writeAsStringSync('name: example\n');
      final flutter = Directory(p.join(project.path, 'ios', 'Flutter'))
        ..createSync(recursive: true);
      File(
        p.join(flutter.path, 'Generated.xcconfig'),
      ).writeAsStringSync('FLUTTER_BUILD_NAME=1.0.6\nFLUTTER_BUILD_NUMBER=6\n');
      File(p.join(flutter.path, 'Release.xcconfig')).writeAsStringSync(
        '#include "Generated.xcconfig"\n'
        'MARKETING_VERSION = 2.5.0\n'
        'CURRENT_PROJECT_VERSION = 25\n',
      );
      await writePbxproj(project, '''
{
	objects = {
		PROJECT = {
			isa = PBXProject;
			buildConfigurationList = PROJECT_CONFIGS;
			targets = (APP);
		};
		PROJECT_CONFIGS = {
			isa = XCConfigurationList;
			buildConfigurations = (PROJECT_RELEASE);
		};
		PROJECT_RELEASE = {
			isa = XCBuildConfiguration;
			buildSettings = {};
			name = Release;
		};
		APP = {
			isa = PBXNativeTarget;
			buildConfigurationList = APP_CONFIGS;
			name = Runner;
			productType = "com.apple.product-type.application";
		};
		APP_CONFIGS = {
			isa = XCConfigurationList;
			buildConfigurations = (APP_RELEASE);
		};
		APP_RELEASE = {
			isa = XCBuildConfiguration;
			baseConfigurationReference = RELEASE_XCCONFIG;
			buildSettings = {
				PRODUCT_BUNDLE_IDENTIFIER = com.example.app;
			};
			name = Release;
		};
		RELEASE_XCCONFIG = {
			isa = PBXFileReference;
			path = Flutter/Release.xcconfig;
			sourceTree = SOURCE_ROOT;
		};
	};
	rootObject = PROJECT;
}
''');

      final runtime = testIPhoneRuntime();
      final resolved = runtime.versions.resolve(
        project.path,
        baseConfiguration: 'Release',
      );
      expect(resolved.toString(), '2.5.0 (25)');
      expect(resolved.shortVersionSource, VersionSource.xcconfig);
      expect(resolved.bundleVersionSource, VersionSource.xcconfig);

      // Empty/unresolved FLUTTER_BUILD_NAME or MARKETING_VERSION falls back
      // cleanly to the other valid key rather than short-circuiting to null.
      File(p.join(flutter.path, 'Release.xcconfig')).writeAsStringSync(
        'FLUTTER_BUILD_NAME = \n'
        r'FLUTTER_BUILD_NUMBER = $(UNSET_BUILD_NUM)'
        '\n'
        'MARKETING_VERSION = 3.1.0\n'
        'CURRENT_PROJECT_VERSION = 31\n',
      );
      expect(
        runtime.versions
            .resolve(project.path, baseConfiguration: 'Release')
            .toString(),
        '3.1.0 (31)',
      );

      File(p.join(flutter.path, 'Release.xcconfig')).writeAsStringSync(
        r'MARKETING_VERSION = $(UNSET_MARKETING)'
        '\n'
        'CURRENT_PROJECT_VERSION = \n'
        'FLUTTER_BUILD_NAME = 4.2.0\n'
        'FLUTTER_BUILD_NUMBER = 42\n',
      );
      expect(
        runtime.versions
            .resolve(project.path, baseConfiguration: 'Release')
            .toString(),
        '4.2.0 (42)',
      );
    },
  );

  test(
    testOn: '!windows',
    'flavor baseConfigurationReference resolves flavor xcconfig version for '
    'request, context, and plist substitutions',
    () async {
      final project = await Directory.systemTemp.createTemp('xcross-flavor-v-');
      addTearDown(() => project.delete(recursive: true));
      File(
        p.join(project.path, 'pubspec.yaml'),
      ).writeAsStringSync('name: example\n');
      final flutter = Directory(p.join(project.path, 'ios', 'Flutter'))
        ..createSync(recursive: true);
      File(p.join(flutter.path, 'prodDebug.xcconfig')).writeAsStringSync(
        'FLUTTER_BUILD_NAME[config=Debug-prod] = 3.4.5\n'
        'FLUTTER_BUILD_NUMBER[config=Debug-prod] = 345\n'
        r'DISPLAY_VERSION = prod-$(FLUTTER_BUILD_NAME)'
        '\n',
      );
      await writePbxproj(project, '''
{
	objects = {
		PROJECT = {
			isa = PBXProject;
			buildConfigurationList = PROJECT_CONFIGS;
			targets = (APP);
		};
		PROJECT_CONFIGS = {
			isa = XCConfigurationList;
			buildConfigurations = (PROJECT_DEBUG_PROD);
		};
		PROJECT_DEBUG_PROD = {
			isa = XCBuildConfiguration;
			buildSettings = {};
			name = "Debug-prod";
		};
		APP = {
			isa = PBXNativeTarget;
			buildConfigurationList = APP_CONFIGS;
			name = Runner;
			productType = "com.apple.product-type.application";
		};
		APP_CONFIGS = {
			isa = XCConfigurationList;
			buildConfigurations = (APP_DEBUG_PROD);
		};
		APP_DEBUG_PROD = {
			isa = XCBuildConfiguration;
			baseConfigurationReference = PROD_DEBUG_XCCONFIG;
			buildSettings = {
				PRODUCT_BUNDLE_IDENTIFIER = com.example.prod;
			};
			name = "Debug-prod";
		};
		PROD_DEBUG_XCCONFIG = {
			isa = PBXFileReference;
			path = Flutter/prodDebug.xcconfig;
			sourceTree = SOURCE_ROOT;
		};
	};
	rootObject = PROJECT;
}
''');

      final packer = FlutterPacker(
        runtime: testIPhoneRuntime(),
        projectRoot: project.path,
        bundleId: 'com.example.prod',
        options: const FlutterBuildOptions(flavor: 'prod'),
      );
      final context = FlutterBuildContext(
        request: packer.request,
        flutterRoot: '/flutter',
      );
      expect(context.versions.toString(), '3.4.5 (345)');
      expect(context.versions.shortVersionSource, VersionSource.xcconfig);
      expect(context.versions.bundleVersionSource, VersionSource.xcconfig);

      final subs = await FlutterBundleAssembler(context).buildSubstitutionMap();
      expect(subs['FLUTTER_BUILD_NAME'], '3.4.5');
      expect(subs['FLUTTER_BUILD_NUMBER'], '345');
      expect(subs['MARKETING_VERSION'], '3.4.5');
      expect(subs['CURRENT_PROJECT_VERSION'], '345');
      expect(subs['DISPLAY_VERSION'], 'prod-3.4.5');
    },
  );

  test(
    testOn: '!windows',
    'Profile and Release configurations resolve versions via '
    'baseConfigurationReference pointing to Release.xcconfig',
    () async {
      final project = await Directory.systemTemp.createTemp('xcross-profile-');
      addTearDown(() => project.delete(recursive: true));
      File(
        p.join(project.path, 'pubspec.yaml'),
      ).writeAsStringSync('name: example\n');
      final flutter = Directory(p.join(project.path, 'ios', 'Flutter'))
        ..createSync(recursive: true);
      File(p.join(flutter.path, 'Release.xcconfig')).writeAsStringSync(
        'MARKETING_VERSION = 5.1.0\n'
        'CURRENT_PROJECT_VERSION = 51\n'
        'MARKETING_VERSION[config=Profile] = 5.1.0-profile\n'
        'CURRENT_PROJECT_VERSION[config=Profile] = 52\n',
      );
      await writePbxproj(project, '''
{
	objects = {
		PROJECT = {
			isa = PBXProject;
			buildConfigurationList = PROJECT_CONFIGS;
			targets = (APP);
		};
		PROJECT_CONFIGS = {
			isa = XCConfigurationList;
			buildConfigurations = (PROJECT_PROFILE, PROJECT_RELEASE);
		};
		PROJECT_PROFILE = {
			isa = XCBuildConfiguration;
			buildSettings = {};
			name = Profile;
		};
		PROJECT_RELEASE = {
			isa = XCBuildConfiguration;
			buildSettings = {};
			name = Release;
		};
		APP = {
			isa = PBXNativeTarget;
			buildConfigurationList = APP_CONFIGS;
			name = Runner;
			productType = "com.apple.product-type.application";
		};
		APP_CONFIGS = {
			isa = XCConfigurationList;
			buildConfigurations = (APP_PROFILE, APP_RELEASE);
		};
		APP_PROFILE = {
			isa = XCBuildConfiguration;
			baseConfigurationReference = RELEASE_XCCONFIG;
			buildSettings = {
				PRODUCT_BUNDLE_IDENTIFIER = com.example.app;
			};
			name = Profile;
		};
		APP_RELEASE = {
			isa = XCBuildConfiguration;
			baseConfigurationReference = RELEASE_XCCONFIG;
			buildSettings = {
				PRODUCT_BUNDLE_IDENTIFIER = com.example.app;
			};
			name = Release;
		};
		RELEASE_XCCONFIG = {
			isa = PBXFileReference;
			path = Flutter/Release.xcconfig;
			sourceTree = SOURCE_ROOT;
		};
	};
	rootObject = PROJECT;
}
''');

      final profilePacker = FlutterPacker(
        runtime: testIPhoneRuntime(),
        projectRoot: project.path,
        bundleId: 'com.example.app',
        options: const FlutterBuildOptions(buildMode: FlutterBuildMode.profile),
      );
      expect(profilePacker.request.versions.toString(), '5.1.0-profile (52)');
      expect(
        profilePacker.request.versions.shortVersionSource,
        VersionSource.xcconfig,
      );
      final profileSubs = await FlutterBundleAssembler(
        FlutterBuildContext(
          request: profilePacker.request,
          flutterRoot: '/flutter',
        ),
      ).buildSubstitutionMap();
      expect(profileSubs['MARKETING_VERSION'], '5.1.0-profile');
      expect(profileSubs['CURRENT_PROJECT_VERSION'], '52');

      final releasePacker = FlutterPacker(
        runtime: testIPhoneRuntime(),
        projectRoot: project.path,
        bundleId: 'com.example.app',
        options: const FlutterBuildOptions(buildMode: FlutterBuildMode.release),
      );
      expect(releasePacker.request.versions.toString(), '5.1.0 (51)');
      expect(
        releasePacker.request.versions.shortVersionSource,
        VersionSource.xcconfig,
      );
      final releaseSubs = await FlutterBundleAssembler(
        FlutterBuildContext(
          request: releasePacker.request,
          flutterRoot: '/flutter',
        ),
      ).buildSubstitutionMap();
      expect(releaseSubs['MARKETING_VERSION'], '5.1.0');
      expect(releaseSubs['CURRENT_PROJECT_VERSION'], '51');
    },
  );

  test(
    testOn: '!windows',
    'project.pbxproj, xcconfig, and pubspec.yaml layer independently',
    () async {
      final project = await Directory.systemTemp.createTemp('xcross-layers-');
      addTearDown(() => project.delete(recursive: true));
      final flutter = Directory(p.join(project.path, 'ios', 'Flutter'))
        ..createSync(recursive: true);
      File(
        p.join(flutter.path, 'Debug.xcconfig'),
      ).writeAsStringSync('FLUTTER_BUILD_NUMBER = 12\n');
      await writePbxproj(project, '''
{
	objects = {
		PROJECT = {
			isa = PBXProject;
			buildConfigurationList = PROJECT_CONFIGS;
			targets = (APP);
		};
		PROJECT_CONFIGS = {
			isa = XCConfigurationList;
			buildConfigurations = (PROJECT_DEBUG);
		};
		PROJECT_DEBUG = {
			isa = XCBuildConfiguration;
			buildSettings = {};
			name = Debug;
		};
		APP = {
			isa = PBXNativeTarget;
			buildConfigurationList = APP_CONFIGS;
			name = Runner;
			productType = "com.apple.product-type.application";
		};
		APP_CONFIGS = {
			isa = XCConfigurationList;
			buildConfigurations = (APP_DEBUG);
		};
		APP_DEBUG = {
			isa = XCBuildConfiguration;
			baseConfigurationReference = DEBUG_XCCONFIG;
			buildSettings = {
				PRODUCT_BUNDLE_IDENTIFIER = com.example.app;
				MARKETING_VERSION = 8.0.0;
				CURRENT_PROJECT_VERSION = 80;
			};
			name = Debug;
		};
		DEBUG_XCCONFIG = {
			isa = PBXFileReference;
			path = Flutter/Debug.xcconfig;
			sourceTree = SOURCE_ROOT;
		};
	};
	rootObject = PROJECT;
}
''');

      // Name from project.pbxproj, number from xcconfig when pubspec has none.
      File(
        p.join(project.path, 'pubspec.yaml'),
      ).writeAsStringSync('name: example\n');
      final withoutPubspec = FlutterPacker(
        runtime: testIPhoneRuntime(),
        projectRoot: project.path,
        bundleId: 'com.example.app',
        options: const FlutterBuildOptions(),
      ).request.versions;
      expect(withoutPubspec.toString(), '8.0.0 (12)');
      expect(withoutPubspec.shortVersionSource, VersionSource.projectFile);
      expect(withoutPubspec.bundleVersionSource, VersionSource.xcconfig);

      // Adding a name-only pubspec version overrides project.pbxproj name
      // while keeping xcconfig's build number.
      File(
        p.join(project.path, 'pubspec.yaml'),
      ).writeAsStringSync('name: example\nversion: 1.5.0\n');
      final withNameOnlyPubspec = FlutterPacker(
        runtime: testIPhoneRuntime(),
        projectRoot: project.path,
        bundleId: 'com.example.app',
        options: const FlutterBuildOptions(),
      ).request.versions;
      expect(withNameOnlyPubspec.toString(), '1.5.0 (12)');
      expect(withNameOnlyPubspec.shortVersionSource, VersionSource.pubspec);
      expect(withNameOnlyPubspec.bundleVersionSource, VersionSource.xcconfig);
    },
  );

  test(
    testOn: '!windows',
    'FlutterPackOperation logs the resolved version and its sources',
    () async {
      final project = await Directory.systemTemp.createTemp('xcross-pack-log-');
      addTearDown(() => project.delete(recursive: true));
      File(
        p.join(project.path, 'pubspec.yaml'),
      ).writeAsStringSync('name: example\nversion: 1.0.7+7\n');
      await writePbxproj(project, '''
{
	objects = {
		APP = {
			isa = PBXNativeTarget;
			buildConfigurationList = APP_CONFIGS;
			name = Runner;
			productType = "com.apple.product-type.application";
		};
		APP_CONFIGS = {
			isa = XCConfigurationList;
			buildConfigurations = (APP_DEBUG);
		};
		APP_DEBUG = {
			isa = XCBuildConfiguration;
			buildSettings = {
				PRODUCT_BUNDLE_IDENTIFIER = com.example.app;
			};
			name = Debug;
		};
	};
}
''');

      final logOutput = RecordingFlutterLogOutput();
      final runtime = testIPhoneRuntime(
        log: Log(output: logOutput),
        resolution: const FlutterResolutionConfiguration(
          executable: '/xcross',
          declarative: true,
        ),
      );

      await expectLater(
        FlutterPackOperation.pack(
          runtime: runtime,
          options: const FlutterBuildOptions(buildName: '2.0.0'),
          projectRoot: project.path,
        ),
        throwsA(isA<FlutterBuildError>()),
      );

      final logged = logOutput.messages.join('\n');
      expect(logged, contains('Version'));
      expect(
        logged,
        contains('2.0.0 (7) · name: --build-name · number: pubspec.yaml'),
      );
    },
  );

  test('DartNative validation preserves a previous Flutter app', () async {
    final project = await Directory.systemTemp.createTemp('xcross-pack-dn-');
    addTearDown(() => project.delete(recursive: true));
    File(
      p.join(project.path, 'pubspec.yaml'),
    ).writeAsStringSync('name: demo\n');
    File(p.join(project.path, 'ios', 'Runner', 'Info.plist'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '<plist version="1.0"><dict><key>CFBundleIdentifier</key> '
        '<string>org.example.demo</string></dict></plist>',
      );
    final runtime = testIPhoneRuntime();
    final previous = File(
      p.join(
        runtime.policy.outputDirectory(project.path),
        'demo.app',
        'Runner',
      ),
    )..createSync(recursive: true);
    await expectLater(
      FlutterPackOperation.pack(
        runtime: runtime,
        options: const FlutterBuildOptions(pub: false),
        projectRoot: project.path,
        dartNative: true,
      ),
      throwsA(
        isA<FlutterBuildError>().having(
          (error) => error.message,
          'message',
          contains('dartnative dependency'),
        ),
      ),
    );
    expect(previous.existsSync(), isTrue);
  });

  test(
    'unreadable xcconfig (FileSystemException) falls back to project.pbxproj',
    () async {
      final project = await Directory.systemTemp.createTemp('xcross-ver-fs-');
      addTearDown(() => project.delete(recursive: true));
      await writePbxproj(project, '''
{
	objects = {
		APP = {
			isa = PBXNativeTarget;
			buildConfigurationList = APP_CONFIGS;
			name = Runner;
			productType = "com.apple.product-type.application";
		};
		APP_CONFIGS = {
			isa = XCConfigurationList;
			buildConfigurations = (APP_DEBUG);
		};
		APP_DEBUG = {
			isa = XCBuildConfiguration;
			buildSettings = {
				MARKETING_VERSION = 3.2.1;
				CURRENT_PROJECT_VERSION = 45;
			};
			name = Debug;
		};
	};
}
''');
      final xcconfigPath = p.join(
        project.path,
        'ios',
        'Flutter',
        'Debug.xcconfig',
      );
      File(xcconfigPath)
        ..createSync(recursive: true)
        ..writeAsStringSync('FLUTTER_BUILD_NAME=9.9.9\n');

      final fs = UnreadableXcconfigFileSystem(unreadablePath: xcconfigPath);
      final resolver = IosBundleVersionsResolver(
        fs,
        PbxProjectReader(fs, p.context),
        XcconfigResolver(fs, p.context),
      );
      final versions = resolver.resolve(project.path);

      expect(versions.toString(), '3.2.1 (45)');
      expect(versions.shortVersionSource, VersionSource.projectFile);
      expect(versions.bundleVersionSource, VersionSource.projectFile);
    },
  );
}

@internal
final class UnreadableXcconfigFileSystem implements HostFileSystemInterface {
  const UnreadableXcconfigFileSystem({required this.unreadablePath});

  final String unreadablePath;

  @override
  File file(String path) =>
      path == unreadablePath ? UnreadableFile(path) : File(path);

  @override
  Directory directory(String path) => Directory(path);

  @override
  Link link(String path) => Link(path);

  @override
  void makeExecutable(String path) {}

  @override
  void setPermissions(String path, int mode) {}

  @override
  Future<void> createArchiveLink(String destination, String target) =>
      Link(destination).create(target);
}

@internal
final class UnreadableFile implements File {
  UnreadableFile(this.path);

  @override
  final String path;

  @override
  File get absolute => this;

  @override
  bool existsSync() => true;

  @override
  String resolveSymbolicLinksSync() => path;

  @override
  String readAsStringSync({Encoding encoding = utf8}) =>
      throw FileSystemException('Permission denied', path);

  @override
  List<String> readAsLinesSync({Encoding encoding = utf8}) =>
      throw FileSystemException('Permission denied', path);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
