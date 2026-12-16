// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/composition/native_host.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_target.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/flutter/flutter_bundle_assembler.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/target/iphone/flutter/iphone_flutter_target.dart';

import '../flutter_test_runtime.dart';

const _pbxproj = r'''
{
  objects = {
    ROOT = {
      isa = PBXProject;
      buildConfigurationList = PLIST;
      targets = (APP);
    };
    PLIST = {
      isa = XCConfigurationList;
      buildConfigurations = (PRELEASE, PPROD);
    };
    PRELEASE = {
      isa = XCBuildConfiguration;
      name = Release;
      buildSettings = {};
    };
    PPROD = {
      isa = XCBuildConfiguration;
      name = "Release-prod";
      buildSettings = {
        PROJECT_ONLY = ProjectValue;
        CONFIG_PRECEDENCE = ProjectValue;
        LAYERED_VALUE = project;
        LAUNCH_SCREEN_STORYBOARD = ProjectLaunch;
      };
    };
    APP = {
      isa = PBXNativeTarget;
      name = Runner;
      productType = "com.apple.product-type.application";
      buildConfigurationList = TLIST;
    };
    TLIST = {
      isa = XCConfigurationList;
      buildConfigurations = (TRELEASE, TPROD);
    };
    TRELEASE = {
      isa = XCBuildConfiguration;
      name = Release;
      buildSettings = {
        LAUNCH_SCREEN_STORYBOARD = DefaultLaunch;
      };
    };
    TPROD = {
      isa = XCBuildConfiguration;
      name = "Release-prod";
      baseConfigurationReference = CONFIG;
      buildSettings = {
        LAUNCH_SCREEN_STORYBOARD = LaunchScreenProd;
        LAYERED_VALUE = "$(inherited).target";
        PLATFORM_VALUE = DefaultValue;
        "PLATFORM_VALUE[sdk=iphoneos*]" = DeviceValue;
        "PLATFORM_VALUE[sdk=iphonesimulator*]" = SimulatorValue;
        LAUNCH_ALIAS = "$(LAUNCH_SCREEN_STORYBOARD)";
        VERSION_ALIAS = "$(MARKETING_VERSION)+$(CURRENT_PROJECT_VERSION)";
        MARKETING_VERSION = 9.9.9;
        CURRENT_PROJECT_VERSION = 99;
      };
    };
    CONFIG = {
      isa = PBXFileReference;
      path = Flutter/Prod.xcconfig;
      sourceTree = SOURCE_ROOT;
    };
  };
  rootObject = ROOT;
}
''';

void main() {
  late Directory project;

  setUp(() {
    project = Directory.systemTemp.createTempSync('xcross_plist_settings_');

    File(
      p.join(project.path, 'pubspec.yaml'),
    ).writeAsStringSync('name: fixture\nversion: 1.0.0+1\n');

    File(p.join(project.path, 'ios', 'Runner.xcodeproj', 'project.pbxproj'))
      ..createSync(recursive: true)
      ..writeAsStringSync(_pbxproj);

    File(p.join(project.path, 'ios', 'Flutter', 'Prod.xcconfig'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        'CONFIG_ONLY = ConfigValue\n'
        'LAUNCH_SCREEN_STORYBOARD = ConfigLaunch\n'
        'CONFIG_PRECEDENCE = ConfigValue\n'
        r'LAYERED_VALUE = $(inherited).xcconfig'
        '\n',
      );
  });

  tearDown(() {
    project.deleteSync(recursive: true);
  });

  Future<Map<String, String>> substitutions({String? sdkName}) {
    final native = detectPlatformHost();
    final host = LinuxHost(
      architecture: 'arm64',
      paths: native.paths,
      fileSystem: native.fileSystem,
    );
    final runtime = testFlutterRuntime(IPhoneFlutterTarget(IPhoneTarget(host)));

    final context = FlutterBuildContext(
      request: FlutterBuildRequest(
        runtime: runtime,
        projectRoot: project.path,
        bundleId: 'com.example.fixture',
        options: const FlutterBuildOptions(
          pub: false,
          flavor: 'prod',
          buildMode: FlutterBuildMode.release,
          buildName: '2.3.4',
          buildNumber: '45',
        ),
      ),
      flutterRoot: p.join(project.path, 'flutter'),
    );

    return FlutterBundleAssembler(
      context,
    ).buildSubstitutionMap(sdkName: sdkName);
  }

  test('loads settings from the selected flavor xcconfig', () async {
    final settings = await substitutions();

    expect(settings['CONFIG_ONLY'], 'ConfigValue');
  });

  test('includes inline project build settings', () async {
    final settings = await substitutions();

    expect(settings['PROJECT_ONLY'], 'ProjectValue');
  });

  test('flavored inline target settings override inherited settings', () async {
    final settings = await substitutions();

    expect(settings['LAUNCH_SCREEN_STORYBOARD'], 'LaunchScreenProd');
  });

  test('target xcconfig overrides inline project settings', () async {
    final settings = await substitutions();

    expect(settings['CONFIG_PRECEDENCE'], 'ConfigValue');
  });

  test('inherits settings across project and target layers', () async {
    final settings = await substitutions();

    expect(settings['LAYERED_VALUE'], 'project.xcconfig.target');
  });

  test('selects conditional inline settings for the selected SDK', () async {
    final device = await substitutions(sdkName: 'iphoneos');
    final simulator = await substitutions(sdkName: 'iphonesimulator');

    expect(device['PLATFORM_VALUE'], 'DeviceValue');
    expect(simulator['PLATFORM_VALUE'], 'SimulatorValue');
  });

  test('expands inline references using final settings', () async {
    final settings = await substitutions();

    expect(
      expandBuildSettings(r'$(LAUNCH_ALIAS)', settings),
      'LaunchScreenProd',
    );

    expect(expandBuildSettings(r'$(VERSION_ALIAS)', settings), '2.3.4+45');
  });

  test('preserves explicit bundle version overrides', () async {
    final settings = await substitutions();

    expect(settings['MARKETING_VERSION'], '2.3.4');
    expect(settings['CURRENT_PROJECT_VERSION'], '45');
    expect(settings['FLUTTER_BUILD_NAME'], '2.3.4');
    expect(settings['FLUTTER_BUILD_NUMBER'], '45');
  });
}
