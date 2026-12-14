// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/shared/flutter/flutter_sdk_host_policy.dart';
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/errors/build_error.dart';
import 'package:xcross/src/shared/flutter/build/flutter_packer.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/flutter/flutter_bundle_assembler.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_options.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';

import '../flutter_test_runtime.dart';

Future<void> _deleteTemp(Directory directory) async {
  try {
    await directory.delete(recursive: true);
  } on PathNotFoundException {
    if (directory.existsSync()) rethrow;
  }
}

@internal
final class RecordingFlutterSdkPolicy
    implements FlutterSdkHostPolicy<LinuxHost> {
  RecordingFlutterSdkPolicy(this.root);
  final String root;
  final List<String> executables = [];
  @override
  Future<String> rootFromExecutable(
    String executable,
    ProcessRunner<LinuxHost> runner,
  ) async {
    executables.add(executable);
    return root;
  }
}

void main() {
  test(
    testOn: '!windows',
    'Debug includes and CLI versions reach the final plist values',
    () async {
      final project = await Directory.systemTemp.createTemp('xcross-plist-');
      addTearDown(() => project.delete(recursive: true));
      File(
        p.join(project.path, 'pubspec.yaml'),
      ).writeAsStringSync('name: example\n');
      final flutter = Directory(p.join(project.path, 'ios', 'Flutter'))
        ..createSync(recursive: true);
      File(p.join(flutter.path, 'Generated.xcconfig')).writeAsStringSync(
        'APP_SUFFIX = \$(inherited)generated\n'
        'BASE = old\n'
        'MARKETING_VERSION = generated-version\n',
      );
      File(p.join(flutter.path, 'Debug.xcconfig')).writeAsStringSync(
        '#include "Generated.xcconfig"\n'
        'APP_SUFFIX[sdk=iphoneos*] = \$(inherited).device\n'
        'DISPLAY_NAME = \$(BASE)\n'
        'BASE = new\n'
        'APP_VERSION = \$(FLUTTER_BUILD_NAME)\n'
        'APP_BUILD = \${FLUTTER_BUILD_NUMBER}\n'
        'SDK_NAME[sdk=iphoneos26.5] = exact-sdk\n'
        'SDK_NAME = generic-sdk\n'
        'CURRENT_PROJECT_VERSION = 2\n',
      );
      final packer = FlutterPacker(
        runtime: testIPhoneRuntime(),
        projectRoot: project.path,
        bundleId: 'com.example.app',
        options: const FlutterBuildOptions(buildName: '5.0', buildNumber: '50'),
      );
      final subs = await FlutterBundleAssembler(
        FlutterBuildContext(request: packer.request, flutterRoot: '/flutter'),
      ).buildSubstitutionMap(sdkName: 'iphoneos26.5');
      final values = [
        for (final value in const [
          r'$(APP_SUFFIX)',
          r'$(DISPLAY_NAME)',
          r'$(APP_VERSION)',
          r'$(APP_BUILD)',
          r'$(SDK_NAME)',
          r'$(MARKETING_VERSION)',
          r'$(CURRENT_PROJECT_VERSION)',
        ])
          expandBuildSettings(value, subs),
      ];
      expect(values, [
        'generated.device',
        'old',
        '5.0',
        '50',
        'exact-sdk',
        '5.0',
        '50',
      ]);
    },
  );

  test(
    testOn: '!windows',
    'selected flavor xcconfig reaches the final plist substitutions',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'xcross-flavor-xcconfig-',
      );
      addTearDown(() => project.delete(recursive: true));

      File(
        p.join(project.path, 'pubspec.yaml'),
      ).writeAsStringSync('name: example\n');

      final flutter = Directory(p.join(project.path, 'ios', 'Flutter'))
        ..createSync(recursive: true);

      File(
        p.join(flutter.path, 'Generated.xcconfig'),
      ).writeAsStringSync('GENERATED_VALUE = generated\n');

      File(p.join(flutter.path, 'prodDebug.xcconfig')).writeAsStringSync(
        '#include "Generated.xcconfig"\n'
        'DISPLAY_NAME[config=Debug-prod] = Production\n'
        'ASSET_PREFIX = prod\n'
        'APP_ICON = AppIcon-\$(ASSET_PREFIX)\n',
      );

      final xcodeproj = Directory(
        p.join(project.path, 'ios', 'Runner.xcodeproj'),
      )..createSync(recursive: true);

      File(p.join(xcodeproj.path, 'project.pbxproj')).writeAsStringSync('''
{
	archiveVersion = 1;
	objects = {
		PROJECT = {
			isa = PBXProject;
			buildConfigurationList = PROJECT_CONFIGS;
			targets = (
				APP,
			);
		};
		PROJECT_CONFIGS = {
			isa = XCConfigurationList;
			buildConfigurations = (
				PROJECT_DEBUG_PROD,
			);
		};
		PROJECT_DEBUG_PROD = {
			isa = XCBuildConfiguration;
			buildSettings = {
			};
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
			buildConfigurations = (
				APP_DEBUG_PROD,
			);
		};
		APP_DEBUG_PROD = {
			isa = XCBuildConfiguration;
			baseConfigurationReference = PROD_CONFIG;
			buildSettings = {
				PRODUCT_BUNDLE_IDENTIFIER = com.example.prod;
			};
			name = "Debug-prod";
		};
		PROD_CONFIG = {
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

      final substitutions = await FlutterBundleAssembler(
        FlutterBuildContext(request: packer.request, flutterRoot: '/flutter'),
      ).buildSubstitutionMap(sdkName: 'iphoneos26.5');

      expect(substitutions['GENERATED_VALUE'], 'generated');
      expect(substitutions['DISPLAY_NAME'], 'Production');
      expect(substitutions['ASSET_PREFIX'], 'prod');
      expect(substitutions['APP_ICON'], 'AppIcon-prod');
    },
  );

  test(
    'explicit and configured roots precede environment without global mutation',
    () async {
      final configured = testIPhoneRuntime(
        resolution: const FlutterResolutionConfiguration(
          executable: '/xcross',
          root: '/configured/flutter',
          environmentRoot: '/environment/flutter',
        ),
      );
      expect(
        await configured.resolveFlutterRoot(
          projectRoot: Directory.systemTemp.path,
          root: '/explicit/flutter',
        ),
        '/explicit/flutter',
      );
      expect(
        await configured.resolveFlutterRoot(
          projectRoot: Directory.systemTemp.path,
        ),
        '/configured/flutter',
      );
      final independent = testIPhoneRuntime(
        resolution: const FlutterResolutionConfiguration(
          executable: '/xcross',
          root: '/independent/flutter',
        ),
      );
      expect(
        await independent.resolveFlutterRoot(
          projectRoot: Directory.systemTemp.path,
        ),
        '/independent/flutter',
      );
      expect(
        await configured.resolveFlutterRoot(
          projectRoot: Directory.systemTemp.path,
        ),
        '/configured/flutter',
      );
    },
  );

  test(
    testOn: '!windows',
    'configured environment precedes project pin and configured tool',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'flutter-resolution-',
      );
      addTearDown(() => project.delete(recursive: true));
      final sdk = Directory(p.join(project.path, 'sdk'))..createSync();
      Directory(p.join(project.path, '.pin')).createSync();
      Link(p.join(project.path, '.pin', 'flutter_sdk')).createSync(sdk.path);
      File(
        p.join(project.path, 'xcross_project.yaml'),
      ).writeAsStringSync('roots:\n  flutterSdk: .pin/flutter_sdk\n');
      final runtime = testIPhoneRuntime(
        resolution: const FlutterResolutionConfiguration(
          executable: '/xcross',
          declarative: true,
          environmentRoot: '/environment/flutter',
          tool: '/tool/flutter/bin/flutter',
        ),
      );
      expect(
        await runtime.resolveFlutterRoot(projectRoot: project.path),
        '/environment/flutter',
      );
      final pinned = testIPhoneRuntime(
        resolution: const FlutterResolutionConfiguration(
          executable: '/xcross',
          declarative: true,
          tool: '/tool/flutter/bin/flutter',
        ),
      );
      expect(
        await pinned.resolveFlutterRoot(projectRoot: project.path),
        sdk.resolveSymbolicLinksSync(),
      );
    },
  );

  test(
    testOn: '!windows',
    'declarative resolution uses configured tool and rejects missing configuration',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'flutter-resolution-',
      );
      addTearDown(() => project.delete(recursive: true));
      final runtime = testIPhoneRuntime(
        resolution: const FlutterResolutionConfiguration(
          executable: '/xcross',
          declarative: true,
          tool: '/configured/flutter/bin/flutter',
        ),
      );
      expect(
        await runtime.resolveFlutterRoot(projectRoot: project.path),
        '/configured/flutter',
      );
      final missing = testIPhoneRuntime(
        resolution: const FlutterResolutionConfiguration(
          executable: '/xcross',
          declarative: true,
        ),
      );
      await expectLater(
        missing.resolveFlutterRoot(projectRoot: project.path),
        throwsA(isA<XcrossBuildError>()),
      );
    },
  );

  test(
    testOn: '!windows',

    'configured shim executable routes selected host SDK strategy',
    () async {
      final project = Directory.systemTemp.createTempSync(
        'xcross_configured_shim_',
      );
      addTearDown(() => project.deleteSync(recursive: true));
      final configured = p.join(project.path, 'mise', 'shims', 'flutter');
      final expected = p.join(project.path, 'selected-flutter');
      final strategy = RecordingFlutterSdkPolicy(expected);
      final runtime = testIPhoneRuntime(
        sdkHostPolicy: strategy,
        resolution: FlutterResolutionConfiguration(
          executable: '/xcross',
          declarative: true,
          tool: configured,
        ),
      );
      expect(
        await runtime.resolveFlutterRoot(projectRoot: project.path),
        expected,
      );
      expect(strategy.executables, [configured]);
    },
  );

  test(
    testOn: '!windows',
    'SDK probing executes a version manager via the Flutter symlink',
    () async {
      final root = Directory.systemTemp.createTempSync('xcross_mise_shim_');
      addTearDown(() => root.deleteSync(recursive: true));
      final sdk = p.join(root.path, 'sdk');
      Directory(p.join(sdk, 'bin')).createSync(recursive: true);
      final manager = File(p.join(root.path, 'mise'))
        ..writeAsStringSync(
          '#!/bin/sh\n'
          'case "\$0" in */flutter) ;; *) exit 1 ;; esac\n'
          'printf "%s\\n" \'{"flutterRoot": "$sdk"}\'\n',
        );
      final link = Link(p.join(root.path, 'flutter'))..createSync(manager.path);
      final runtime = testIPhoneRuntime(
        resolution: FlutterResolutionConfiguration(
          executable: '/xcross',
          tool: link.path,
        ),
      );
      runtime.host.fileSystem.makeExecutable(manager.path);

      expect(await runtime.resolveFlutterRoot(projectRoot: root.path), sdk);
    },
  );

  test(
    testOn: '!windows',
    'copies every SwiftPM dylib into Frameworks',
    () async {
      final tmp = await Directory.systemTemp.createTemp('flutter_packer_test-');
      try {
        final frameworks = Directory(p.join(tmp.path, 'Frameworks'))
          ..createSync();
        final aggregate = File(p.join(tmp.path, 'libAggregate.dylib'))
          ..writeAsStringSync('aggregate');
        final dependency = File(p.join(tmp.path, 'libDependency.dylib'))
          ..writeAsStringSync('dependency');

        await testIPhoneRuntime().frameworks.copyPluginLibraries(
          [
            SwiftPmDynamicProduct(
              libraryPath: aggregate.path,
              packageIdentity: null,
            ),
            SwiftPmDynamicProduct(
              libraryPath: dependency.path,
              packageIdentity: 'dependency-1.0.0',
              minimumOsVersion: '13.0',
            ),
          ],
          frameworks.path,
          infoPlist: (product) => swiftPmDynamicProductInfoPlist(
            product,
            deploymentTarget: '15.0',
            device: true,
          ),
        );

        expect(
          File(
            p.join(frameworks.path, 'Aggregate.framework', 'Aggregate'),
          ).readAsStringSync(),
          'aggregate',
        );
        expect(
          File(
            p.join(frameworks.path, 'Dependency.framework', 'Dependency'),
          ).readAsStringSync(),
          'dependency',
        );
        final plist = File(
          p.join(frameworks.path, 'Dependency.framework', 'Info.plist'),
        ).readAsStringSync();
        expect(plist, contains('<string>dependency-1.0.0.Dependency</string>'));
        expect(plist, contains('<string>FMWK</string>'));
        expect(plist, contains('<string>13.0</string>'));
        expect(
          File(
            p.join(frameworks.path, 'Aggregate.framework', 'Info.plist'),
          ).readAsStringSync(),
          allOf(
            contains('<string>aggregate.Aggregate</string>'),
            contains('<string>15.0</string>'),
          ),
        );
        expect(
          frameworks.listSync().where((e) => e.path.endsWith('.dylib')),
          isEmpty,
        );
      } finally {
        await _deleteTemp(tmp);
      }
    },
  );

  test(
    testOn: '!windows',
    'copies native-asset frameworks recursively into Frameworks',
    () async {
      final tmp = await Directory.systemTemp.createTemp(
        'native_framework_test-',
      );
      try {
        final source = Directory(p.join(tmp.path, 'Foo.framework'))
          ..createSync();
        File(p.join(source.path, 'Foo')).writeAsStringSync('binary');
        Directory(p.join(source.path, 'Resources')).createSync();
        File(
          p.join(source.path, 'Resources', 'Info.plist'),
        ).writeAsStringSync('plist');
        final destination = Directory(p.join(tmp.path, 'Frameworks'))
          ..createSync();

        await testIPhoneRuntime().frameworks.copyNativeAssetFrameworks([
          source.path,
        ], destination.path);

        expect(
          File(
            p.join(destination.path, 'Foo.framework', 'Foo'),
          ).readAsStringSync(),
          'binary',
        );
        expect(
          File(
            p.join(
              destination.path,
              'Foo.framework',
              'Resources',
              'Info.plist',
            ),
          ).readAsStringSync(),
          'plist',
        );
      } finally {
        await _deleteTemp(tmp);
      }
    },
  );
  test('physical and simulator output policies cannot overlap', () {
    final iphone = testIPhoneRuntime().policy;
    final simulator = testSimulatorRuntime().policy;
    expect(iphone.outputDirectory('/project'), '/project/build/xcross-ios');
    expect(
      simulator.outputDirectory('/project'),
      '/project/build/xcross-ios-simulator',
    );
    expect(
      iphone.buildDirectory('/project', 'xcross-flutter-debug'),
      '/project/build/xcross-flutter-debug',
    );
    expect(
      simulator.buildDirectory('/project', 'xcross-flutter-debug'),
      '/project/build/xcross-ios-simulator/xcross-flutter-debug',
    );
    expect(iphone.workspaceSuffix, '');
    expect(simulator.workspaceSuffix, '-simulator');
    expect(
      iphone.binaryArtifactDirectory,
      isNot(simulator.binaryArtifactDirectory),
    );
  });
}
