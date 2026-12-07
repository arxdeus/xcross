// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@TestOn('!windows')
library;

import 'dart:io';

import 'package:darwin_sdk_kit/target/iphone/iphone_build_platform.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_build_platform.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';

import '../flutter_test_runtime.dart';

void main() {
  late Directory tmp;
  test('resolves simulator triples while preserving device default', () {
    final target = testIPhoneRuntime().deployments.resolve(
      tmp.path,
      platform: const SimulatorBuildPlatform(),
    );
    expect(target.platform, isA<SimulatorBuildPlatform>());
    expect(target.buildTriple, 'arm64-apple-ios13.0-simulator');
    expect(target.swiftSdkTriple, 'arm64-apple-ios-simulator');
    expect(target.linkerPlatform, 'ios-simulator');
    expect(target.minimumVersionFlag, '-mios-simulator-version-min=13.0');
    expect(
      testIPhoneRuntime().deployments
          .resolve(tmp.path, platform: const IPhoneBuildPlatform())
          .platform,
      isA<IPhoneBuildPlatform>(),
    );
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp(
      'xcross_ios_deployment_target-',
    );
  });

  tearDown(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  Future<void> writeAppFrameworkInfoPlist(String minimumOsVersion) async {
    final dir = Directory(p.join(tmp.path, 'ios', 'Flutter'));
    await dir.create(recursive: true);
    await File(p.join(dir.path, 'AppFrameworkInfo.plist')).writeAsString(
      '<?xml version="1.0"?>\n'
      '<plist version="1.0">\n'
      '<dict>\n'
      '\t<key>MinimumOSVersion</key>\n'
      '\t<string>$minimumOsVersion</string>\n'
      '</dict>\n'
      '</plist>\n',
    );
  }

  Future<void> writePbxproj(
    String content, {
    String xcodeproj = 'Runner.xcodeproj',
  }) async {
    final dir = Directory(p.join(tmp.path, 'ios', xcodeproj));
    await dir.create(recursive: true);
    await File(p.join(dir.path, 'project.pbxproj')).writeAsString(content);
  }

  test(
    'resolves deployment target version and build triple from pbxproj',
    () async {
      await writePbxproj('IPHONEOS_DEPLOYMENT_TARGET = 15.6;\n');

      expect(
        testIPhoneRuntime().deployments
            .resolve(tmp.path, platform: const IPhoneBuildPlatform())
            .version,
        '15.6',
      );
      expect(
        testIPhoneRuntime().deployments
            .resolve(tmp.path, platform: const IPhoneBuildPlatform())
            .buildTriple,
        'arm64-apple-ios15.6',
      );
    },
  );

  test(
    'strips optional quotes around pbxproj deployment target values',
    () async {
      await writePbxproj('IPHONEOS_DEPLOYMENT_TARGET = "14.2";\n');

      expect(
        testIPhoneRuntime().deployments
            .resolve(tmp.path, platform: const IPhoneBuildPlatform())
            .version,
        '14.2',
      );
    },
  );

  test(
    'selects the highest numeric deployment target from multiple values',
    () async {
      await writePbxproj('''
IPHONEOS_DEPLOYMENT_TARGET = 15.6;
IPHONEOS_DEPLOYMENT_TARGET = 15.10;
IPHONEOS_DEPLOYMENT_TARGET = 14.9;
''');

      expect(
        testIPhoneRuntime().deployments
            .resolve(tmp.path, platform: const IPhoneBuildPlatform())
            .version,
        '15.10',
      );
    },
  );

  test(
    r'ignores $(VAR) and malformed pbxproj deployment target values',
    () async {
      await writePbxproj(r'''
IPHONEOS_DEPLOYMENT_TARGET = $(IPHONEOS_DEPLOYMENT_TARGET);
IPHONEOS_DEPLOYMENT_TARGET = ios15;
IPHONEOS_DEPLOYMENT_TARGET = 16.1;
''');

      expect(
        testIPhoneRuntime().deployments
            .resolve(tmp.path, platform: const IPhoneBuildPlatform())
            .version,
        '16.1',
      );
    },
  );

  test('falls back to MinimumOSVersion from AppFrameworkInfo.plist', () async {
    await writePbxproj('IPHONEOS_DEPLOYMENT_TARGET = ios15;\n');
    await writeAppFrameworkInfoPlist('12.4');

    expect(
      testIPhoneRuntime().deployments
          .resolve(tmp.path, platform: const IPhoneBuildPlatform())
          .version,
      '12.4',
    );
  });

  test('uses alternate xcodeproj when Runner.xcodeproj is absent', () async {
    await writePbxproj(
      'IPHONEOS_DEPLOYMENT_TARGET = 17.0;\n',
      xcodeproj: 'App.xcodeproj',
    );

    expect(
      testIPhoneRuntime().deployments
          .resolve(tmp.path, platform: const IPhoneBuildPlatform())
          .version,
      '17.0',
    );
  });

  test(
    'prefers Runner.xcodeproj when alternate xcodeproj also exists',
    () async {
      await writePbxproj(
        'IPHONEOS_DEPLOYMENT_TARGET = 17.0;\n',
        xcodeproj: 'App.xcodeproj',
      );
      await writePbxproj('IPHONEOS_DEPLOYMENT_TARGET = 16.0;\n');

      expect(
        testIPhoneRuntime().deployments
            .resolve(tmp.path, platform: const IPhoneBuildPlatform())
            .version,
        '16.0',
      );
    },
  );

  test(
    'selects alternate xcodeproj deterministically by sorted path',
    () async {
      await writePbxproj(
        'IPHONEOS_DEPLOYMENT_TARGET = 18.0;\n',
        xcodeproj: 'Zed.xcodeproj',
      );
      await writePbxproj(
        'IPHONEOS_DEPLOYMENT_TARGET = 17.0;\n',
        xcodeproj: 'App.xcodeproj',
      );

      expect(
        testIPhoneRuntime().deployments
            .resolve(tmp.path, platform: const IPhoneBuildPlatform())
            .version,
        '17.0',
      );
    },
  );

  Future<void> writePluginPackage(String name, String platforms) async {
    final dir = Directory(p.join(tmp.path, 'deps', name, 'ios', name));
    await dir.create(recursive: true);
    await File(p.join(dir.path, 'Package.swift')).writeAsString('''
// swift-tools-version: 5.9
import PackageDescription

// platforms: [.iOS("99.0")]
let package = Package(
    name: "$name",
    platforms: [$platforms],
    targets: [.target(name: "$name")]
)
''');
  }

  Future<void> writePluginDependencies(
    List<String> names,
  ) => File(p.join(tmp.path, '.flutter-plugins-dependencies')).writeAsString(
    '{"plugins":{"ios":[${[for (final name in names) '{"name":"$name","path":"deps/$name"}'].join(',')}]}}',
  );

  test(
    'raises the deployment target to the highest plugin package floor',
    () async {
      await writePbxproj('IPHONEOS_DEPLOYMENT_TARGET = 15.0;\n');
      await writePluginPackage('first_plugin', '.iOS("16.0"), .macOS("10.15")');
      await writePluginPackage('second_plugin', '.iOS(.v16_4)');
      await writePluginPackage('third_plugin', '.iOS(.v12)');
      await writePluginDependencies([
        'first_plugin',
        'second_plugin',
        'third_plugin',
      ]);

      final target = testIPhoneRuntime().deployments.resolve(
        tmp.path,
        platform: const SimulatorBuildPlatform(),
      );
      expect(target.version, '16.4');
      expect(target.buildTriple, 'arm64-apple-ios16.4-simulator');
      expect(target.minimumVersionFlag, '-mios-simulator-version-min=16.4');
    },
  );

  test('keeps a project target above every plugin package floor', () async {
    await writePbxproj('IPHONEOS_DEPLOYMENT_TARGET = 17.0;\n');
    await writePluginPackage('first_plugin', '.iOS("16.0")');
    await writePluginDependencies(['first_plugin']);

    expect(
      testIPhoneRuntime().deployments
          .resolve(tmp.path, platform: const IPhoneBuildPlatform())
          .version,
      '17.0',
    );
  });

  test(
    'returns 13.0 fallback when no deployment target source is usable',
    () async {
      await writePbxproj('IPHONEOS_DEPLOYMENT_TARGET = ios15;\n');
      await writeAppFrameworkInfoPlist(r'$(MINIMUM_OS_VERSION)');

      expect(
        testIPhoneRuntime().deployments
            .resolve(tmp.path, platform: const IPhoneBuildPlatform())
            .version,
        '13.0',
      );
      expect(IosDeploymentTarget.fallbackVersion, '13.0');
    },
  );
}
