// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:darwin_sdk_kit/shared/tbd/tbd_linker_diagnostic.dart';
import 'package:darwin_sdk_kit/target/iphone/iphone_build_platform.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_build_platform.dart';
import 'package:darwin_sdk_kit/target/simulator/simulator_target.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/windows/apple/windows_command_line_spiller.dart';
import 'package:xcross/src/shared/apple/lld_linker_version.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/cocoapods/pod_products.dart';
import 'package:xcross/src/shared/flutter/build/build_warnings.dart';
import 'package:xcross/src/shared/flutter/build/plugin_registration.dart';
import 'package:xcross/src/shared/flutter/build/project_runner.dart';
import 'package:xcross/src/shared/flutter/build/project_runner_sources.dart';
import 'package:xcross/src/shared/flutter/build/ui_scene_migration.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';
import 'package:xcross/src/target/simulator/flutter/simulator_flutter_target.dart';

import '../../log_fixture.dart';
import '../flutter_test_runtime.dart';

/// A Flutter-template-shaped project: Runner app + RunnerTests, with Debug,
/// Release, and flavored Release-prod configurations.
const _pbxproj = r'''
// !$*UTF8*$!
{
	archiveVersion = 1;
	objectVersion = 54;
	objects = {
		AA01 /* Runner */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = BB01;
			buildPhases = (
				SS01,
			);
			name = Runner;
			productName = Runner;
			productType = "com.apple.product-type.application";
		};
		AA02 /* RunnerTests */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = BB01;
			buildPhases = (
				SS02,
			);
			name = RunnerTests;
			productType = "com.apple.product-type.bundle.unit-test";
		};
		SS01 = {
			isa = PBXSourcesBuildPhase;
			files = (
				FB01,
				FB02,
				FB03,
				FB04,
			);
		};
		SS02 = {
			isa = PBXSourcesBuildPhase;
			files = (
				FB05,
			);
		};
		FB01 = { isa = PBXBuildFile; fileRef = FR01; };
		FB02 = { isa = PBXBuildFile; fileRef = FR02; };
		FB03 = { isa = PBXBuildFile; fileRef = FR03; };
		FB04 = { isa = PBXBuildFile; fileRef = FR04; };
		FB05 = { isa = PBXBuildFile; fileRef = FR05; };
		FR01 = { isa = PBXFileReference; path = AppDelegate.swift; sourceTree = "<group>"; };
		FR02 = { isa = PBXFileReference; path = SceneDelegate.swift; sourceTree = "<group>"; };
		FR03 = { isa = PBXFileReference; path = GeneratedPluginRegistrant.m; sourceTree = "<group>"; };
		FR04 = { isa = PBXFileReference; path = Helper.m; sourceTree = "<group>"; };
		FR05 = { isa = PBXFileReference; path = RunnerTests.swift; sourceTree = "<group>"; };
		GR00 = {
			isa = PBXGroup;
			children = (
				GR01,
				GR02,
			);
			sourceTree = "<group>";
		};
		GR01 = {
			isa = PBXGroup;
			children = (
				FR01,
				FR02,
				FR03,
				FR04,
			);
			path = Runner;
			sourceTree = "<group>";
		};
		GR02 = {
			isa = PBXGroup;
			children = (
				FR05,
			);
			path = RunnerTests;
			sourceTree = "<group>";
		};
		CC01 = {
			isa = XCBuildConfiguration;
			buildSettings = {
				PRODUCT_BUNDLE_IDENTIFIER = com.example.app;
				PRODUCT_MODULE_NAME = "$(PRODUCT_NAME:c99extidentifier)";
				SWIFT_OBJC_BRIDGING_HEADER = "Runner/Runner-Bridging-Header.h";
			};
			name = Debug;
		};
		CC02 = {
			isa = XCBuildConfiguration;
			buildSettings = {
				PRODUCT_BUNDLE_IDENTIFIER = com.example.app;
				PRODUCT_MODULE_NAME = ReleaseRunner;
				SWIFT_OBJC_BRIDGING_HEADER = "Runner/Release-Bridging-Header.h";
			};
			name = Release;
		};
		CC03 = {
			isa = XCBuildConfiguration;
			buildSettings = {
				PRODUCT_BUNDLE_IDENTIFIER = com.example.app.prod;
				PRODUCT_MODULE_NAME = "Prod Runner";
				SWIFT_OBJC_BRIDGING_HEADER = "Runner/Prod-Bridging-Header.h";
			};
			name = "Release-prod";
		};
		BB01 = {
			isa = XCConfigurationList;
			buildConfigurations = (
				CC01,
				CC02,
				CC03,
			);
		};
	};
	rootObject = PP01;
}
''';

const _templateAppDelegate = '''
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
''';

const _legacyAppDelegate = '''
import Flutter
import UIKit

@UIApplicationMain
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
''';

const _templateSceneDelegate = '''
import Flutter
import UIKit

// The template's scene delegate is empty.
class SceneDelegate: FlutterSceneDelegate {

}
''';

void main() {
  late Directory project;
  const fileSystem = RunnerTestFileSystem();
  final projects = PbxProjectReader(fileSystem, p.context);

  setUp(() => project = Directory.systemTemp.createTempSync('xcross-runner-'));
  tearDown(() => project.deleteSync(recursive: true));

  File write(String relative, String text) =>
      File(p.joinAll([project.path, ...relative.split('/')]))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);

  void templateProject({String appDelegate = _templateAppDelegate}) {
    write('ios/Runner.xcodeproj/project.pbxproj', _pbxproj);
    write('ios/Runner/AppDelegate.swift', appDelegate);
    write('ios/Runner/SceneDelegate.swift', _templateSceneDelegate);
    write(
      'ios/Runner/GeneratedPluginRegistrant.m',
      '#import <a_plugin/APlugin.h>',
    );
    write('ios/Runner/Helper.m', '@implementation Helper @end');
    write(
      'ios/Runner/Runner-Bridging-Header.h',
      '#import "GeneratedPluginRegistrant.h"',
    );
    write('ios/RunnerTests/RunnerTests.swift', 'import XCTest');
  }

  ProjectRunnerSources discover({
    String baseConfiguration = 'Debug',
    String? flavor,
  }) => ProjectRunnerSources.discover(
    project.path,
    fileSystem: fileSystem,
    paths: p.context,
    projects: projects,
    baseConfiguration: baseConfiguration,
    flavor: flavor,
  );

  group('source discovery', () {
    test('only generates symbols for swift target catalogs when enabled', () {
      templateProject();
      final catalog = write(
        'ios/Runner/Assets.xcassets/Contents.json',
        '{}',
      ).parent.path;
      write('ios/Tests.xcassets/Contents.json', '{}');
      final projectFile = _pbxproj
          .replaceFirst('SS01,', 'SS01, RR01,')
          .replaceFirst('SS01 = {', '''
        RR01 = {isa = PBXResourcesBuildPhase; files = (RB01,);};
        RB01 = {isa = PBXBuildFile; fileRef = RC01;};
        RC01 = {isa = PBXFileReference; path = Runner/Assets.xcassets; sourceTree = SOURCE_ROOT;};
        SS01 = {''');
      for (final key in [
        'ASSETCATALOG_COMPILER_GENERATE_ASSET_SYMBOLS',
        'ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS',
      ]) {
        write(
          'ios/Runner.xcodeproj/project.pbxproj',
          projectFile.replaceFirst(
            'PRODUCT_MODULE_NAME = ReleaseRunner;',
            '$key = NO;',
          ),
        );
        expect(discover().assetCatalogs, [catalog]);
        expect(discover(baseConfiguration: 'Release').assetCatalogs, isEmpty);
      }
    });

    test(
      'resolves linker and visibility settings for the selected configuration',
      () {
        templateProject();
        write(
          'ios/Runner.xcodeproj/project.pbxproj',
          _pbxproj
              .replaceFirst('PRODUCT_MODULE_NAME = ReleaseRunner;', r'''
        PRODUCT_MODULE_NAME = ReleaseRunner;
        DEAD_CODE_STRIPPING = NO;
        GCC_SYMBOLS_PRIVATE_EXTERN = YES;
        OTHER_LDFLAGS = ("$(inherited)", "-ObjC", "-Wl,-no_fixup_chains");''')
              .replaceFirst('PRODUCT_MODULE_NAME = "Prod Runner";', '''
        PRODUCT_MODULE_NAME = "Prod Runner";
        DEAD_CODE_STRIPPING = YES;
        GCC_SYMBOLS_PRIVATE_EXTERN = NO;
        OTHER_LDFLAGS = "-fixup_chains";'''),
        );
        final release = discover(baseConfiguration: 'Release');
        expect(release.deadCodeStripping, isFalse);
        expect(release.privateExtern, isTrue);
        expect(release.linkObjc, isTrue);
        expect(release.chainedFixups, isFalse);
        final prod = discover(baseConfiguration: 'Release', flavor: 'prod');
        expect(prod.deadCodeStripping, isTrue);
        expect(prod.privateExtern, isFalse);
        expect(prod.linkObjc, isFalse);
        expect(prod.chainedFixups, isTrue);
        expect(discover().deadCodeStripping, isNull);
      },
    );

    test(
      'discovers Runner target sources without the generated registrant',
      () {
        templateProject();
        final sources = discover();
        expect(sources.swift.map(p.basename), [
          'AppDelegate.swift',
          'SceneDelegate.swift',
        ]);
        expect(sources.objc.map(p.basename), ['Helper.m']);
        expect(
          sources.bridgingHeader,
          p.join(project.path, 'ios', 'Runner', 'Runner-Bridging-Header.h'),
        );
        expect(sources.moduleName, 'Runner');
        expect(sources.headerDirectories, [
          p.join(project.path, 'ios', 'Runner'),
        ]);
        expect(sources.usesImplicitEngine, isTrue);
        expect(sources.registersPluginsAtLaunch, isFalse);
        expect(sources.sceneDelegateHasCode, isFalse);
        expect(sources.hasMainFile, isFalse);
        expect(sources.hasSwiftMainFile, isFalse);
        expect(sources.hasObjcMainFile, isFalse);
        expect(sources.usesCpp, isFalse);
      },
    );

    test(
      'resolves active Release and flavored build configuration settings',
      () {
        templateProject();
        write('ios/Runner/Release-Bridging-Header.h', '// release');
        write('ios/Runner/Prod-Bridging-Header.h', '// prod');

        final release = discover(baseConfiguration: 'Release');
        expect(release.moduleName, 'ReleaseRunner');
        expect(
          release.bridgingHeader,
          p.join(project.path, 'ios', 'Runner', 'Release-Bridging-Header.h'),
        );

        final prod = discover(baseConfiguration: 'Release', flavor: 'prod');
        expect(prod.moduleName, 'Prod_Runner');
        expect(
          prod.bridgingHeader,
          p.join(project.path, 'ios', 'Runner', 'Prod-Bridging-Header.h'),
        );
      },
    );

    test(
      'without a project file every Runner source including .cpp/.mm is used',
      () {
        write('ios/Runner/AppDelegate.m', '@implementation AppDelegate @end');
        write('ios/Runner/main.m', 'int main() { return 0; }');
        write('ios/Runner/NativeBridge.mm', 'extern "C" void bridge() {}');
        write(
          'ios/Runner/MathKernel.cpp',
          'int add(int a, int b) { return a + b; }',
        );
        write('ios/Runner/GeneratedPluginRegistrant.m', '');
        write('ios/Runner/Info.plist', '<plist/>');
        final sources = discover();
        expect(sources.swift, isEmpty);
        expect(sources.objc.map(p.basename), [
          'AppDelegate.m',
          'MathKernel.cpp',
          'NativeBridge.mm',
          'main.m',
        ]);
        expect(sources.hasMainFile, isTrue);
        expect(sources.hasSwiftMainFile, isFalse);
        expect(sources.hasObjcMainFile, isTrue);
        expect(sources.usesCpp, isTrue);
        expect(sources.bridgingHeader, isNull);
        expect(sources.moduleName, 'Runner');
      },
    );

    test(
      'mixed Swift and main.m sets hasObjcMainFile without hasSwiftMainFile',
      () {
        write('ios/Runner/AppDelegate.swift', _templateAppDelegate);
        write('ios/Runner/main.m', 'int main() { return 0; }');
        final sources = discover();
        expect(sources.swift.map(p.basename), ['AppDelegate.swift']);
        expect(sources.objc.map(p.basename), ['main.m']);
        expect(sources.hasSwiftMainFile, isFalse);
        expect(sources.hasObjcMainFile, isTrue);
        expect(sources.hasMainFile, isTrue);
      },
    );

    test('main.swift sets hasSwiftMainFile', () {
      write('ios/Runner/main.swift', 'import UIKit');
      final sources = discover();
      expect(sources.hasSwiftMainFile, isTrue);
      expect(sources.hasObjcMainFile, isFalse);
    });

    test('no ios/Runner sources at all is empty', () {
      expect(discover().isEmpty, isTrue);
    });

    test(r'strips ${PROJECT_DIR}/ from SWIFT_OBJC_BRIDGING_HEADER', () {
      write(
        'ios/Runner.xcodeproj/project.pbxproj',
        _pbxproj.replaceFirst(
          'SWIFT_OBJC_BRIDGING_HEADER = "Runner/Runner-Bridging-Header.h";',
          r'SWIFT_OBJC_BRIDGING_HEADER = "${PROJECT_DIR}/Runner/Custom-Bridging-Header.h";',
        ),
      );
      write('ios/Runner/AppDelegate.swift', _templateAppDelegate);
      write('ios/Runner/Custom-Bridging-Header.h', '// custom');

      final sources = discover();
      expect(
        sources.bridgingHeader,
        p.join(project.path, 'ios', 'Runner', 'Custom-Bridging-Header.h'),
      );
    });

    test('the generated scene delegate avoids the name of the project one', () {
      templateProject();
      String generated(String name, String source) {
        final file = write('ios/Runner/$name', source);
        addTearDown(() => file.existsSync() ? file.deleteSync() : null);
        return discover().generatedSceneDelegateClass;
      }

      // Swift classes are `Runner.SceneDelegate` at run time.
      expect(discover().generatedSceneDelegateClass, 'SceneDelegate');
      expect(
        generated(
          'SceneDelegate.swift',
          '@objc(SceneDelegate) class Scene: FlutterSceneDelegate {}',
        ),
        'RunnerSceneDelegate',
      );
      write('ios/Runner/SceneDelegate.swift', _templateSceneDelegate);
      expect(
        generated('Helper.m', '@implementation SceneDelegateHelper\n@end'),
        'SceneDelegate',
      );
      expect(
        generated('Helper.m', '@implementation SceneDelegate\n@end'),
        'RunnerSceneDelegate',
      );
    });

    test('pre-UIScene registration and scene delegate code are detected', () {
      templateProject(appDelegate: _legacyAppDelegate);
      write(
        'ios/Runner/SceneDelegate.swift',
        'class SceneDelegate: FlutterSceneDelegate {\n'
            '  override func sceneDidBecomeActive(_ scene: UIScene) {}\n'
            '}\n',
      );
      final sources = discover();
      expect(sources.usesImplicitEngine, isFalse);
      expect(sources.registersPluginsAtLaunch, isTrue);
      expect(sources.sceneDelegateHasCode, isTrue);
      expect(
        ProjectRunnerSources.isEmptySceneDelegate(_templateSceneDelegate),
        isTrue,
      );
      expect(
        ProjectRunnerSources.isEmptySceneDelegate(
          '@implementation SceneDelegate\n@end',
        ),
        isTrue,
      );
    });
  });

  group('RunnerMode and ProjectRunner fallback and warnings', () {
    late TestLogOutput output;
    late List<ProjectRunnerSources> compiled;

    setUp(() {
      output = TestLogOutput();
      compiled = [];
    });

    ProjectRunner runner({
      Map<String, String> environment = const {'XCROSS_RUNNER': 'project'},
      ProjectRunnerSources Function()? discoverOverride,
      ProjectRunnerCompile? compile,
      bool verbose = false,
      BuildWarnings? warnings,
    }) {
      final log = Log(output: output, verbose: verbose);
      return ProjectRunner(
        environmentValue: (name) => environment[name],
        discover: discoverOverride ?? discover,
        compile:
            compile ??
            (sources) async {
              compiled.add(sources);
              return '/out/Runner';
            },
        warnings: warnings ?? BuildWarnings(log),
        log: log,
      );
    }

    String text() => output.messages.join('\n');

    test('RunnerMode.parse handles empty, shim, project, and typos', () {
      expect(RunnerMode.parse(null), (
        mode: RunnerMode.project,
        invalidValue: null,
      ));
      expect(RunnerMode.parse('  '), (
        mode: RunnerMode.project,
        invalidValue: null,
      ));
      expect(RunnerMode.parse('shim'), (
        mode: RunnerMode.shim,
        invalidValue: null,
      ));
      expect(RunnerMode.parse(' SHIM '), (
        mode: RunnerMode.shim,
        invalidValue: null,
      ));
      expect(RunnerMode.parse(' Project '), (
        mode: RunnerMode.project,
        invalidValue: null,
      ));
      expect(RunnerMode.parse(' native '), (
        mode: RunnerMode.project,
        invalidValue: 'native',
      ));
    });

    test('reads XCROSS_RUNNER case-insensitively on Windows hosts', () async {
      templateProject();
      final windowsHost = WindowsHost(
        architecture: 'x64',
        environment: const {'xcross_runner': 'project'},
        currentDirectory: project.path,
        temporaryDirectory: Directory.systemTemp.path,
      );
      final log = Log(output: output);
      final processRunner = ProcessRunner(
        windowsHost,
        log: log,
        stdinStream: const Stream<List<int>>.empty(),
        stdoutSink: stdout,
        stderrSink: stderr,
      );
      final projectRunner = ProjectRunner(
        environmentValue: (name) => processRunner.environmentValue(
          processRunner.effectiveEnvironment,
          name,
        ),
        discover: discover,
        compile: (sources) async {
          compiled.add(sources);
          return '/out/Runner';
        },
        warnings: BuildWarnings(log),
        log: log,
      );
      expect(await projectRunner.build(), '/out/Runner');
      expect(compiled, hasLength(1));
    });

    test('only explicit shim skips discovery', () async {
      templateProject();

      expect(
        await runner(environment: const {'XCROSS_RUNNER': 'shim'}).build(),
        isNull,
      );
      expect(compiled, isEmpty);
      expect(output.messages, isEmpty);
    });

    test('unrecognized XCROSS_RUNNER value warns and uses project', () async {
      templateProject();
      final log = Log(output: output);
      final warnings = BuildWarnings(log);
      final result = await runner(
        environment: const {'XCROSS_RUNNER': 'native'},
        warnings: warnings,
      ).build();
      expect(result, '/out/Runner');
      expect(compiled, hasLength(1));
      expect(text(), contains('[build.runner_mode_unknown]'));
      expect(text(), contains('XCROSS_RUNNER="native"'));
      expect(text(), contains('hint: '));
      expect(
        warnings.takeSummary(),
        'Build finished with 1 warning: build.runner_mode_unknown ×1',
      );
    });

    test('default compiles the template quietly', () async {
      templateProject();
      expect(await runner(environment: const {}).build(), '/out/Runner');
      expect(compiled.single.swift, hasLength(2));
      expect(
        text(),
        contains('Runner: compiling the project sources (2 Swift, 1'),
      );
    });

    test('discovery errors stop the build', () async {
      await expectLater(
        runner(
          discoverOverride: () =>
              throw const FileSystemException('permission denied'),
        ).build(),
        throwsA(
          isA<FlutterBuildError>().having(
            (e) => e.message,
            'message',
            contains('permission denied'),
          ),
        ),
      );
      expect(compiled, isEmpty);
    });

    test('compile errors stop the build and preserve diagnostics', () async {
      templateProject();
      await expectLater(
        runner(
          compile: (_) async => throw FlutterBuildError(
            "AppDelegate.swift:3: error: no such module 'example_plugin'",
          ),
        ).build(),
        throwsA(
          isA<FlutterBuildError>().having(
            (e) => e.message,
            'message',
            contains("no such module 'example_plugin'"),
          ),
        ),
      );
      expect(text(), isNot(contains('generic runner')));
    });

    test('no sources warns and falls back', () async {
      expect(await runner().build(), isNull);
      expect(text(), contains('[build.runner_project_failed]'));
      expect(text(), contains('no Swift or Objective-C sources'));
      expect(compiled, isEmpty);
    });

    test(
      'legacy registration and scene delegate code warn through BuildWarnings',
      () async {
        templateProject(appDelegate: _legacyAppDelegate);
        write(
          'ios/Runner/SceneDelegate.swift',
          'class SceneDelegate: FlutterSceneDelegate { var x = 1 }',
        );
        final log = Log(output: output);
        final warnings = BuildWarnings(log);
        expect(await runner(warnings: warnings).build(), '/out/Runner');
        expect(text(), contains('[build.runner_legacy_registration]'));
        expect(text(), contains('[build.runner_scene_delegate_replaced]'));
        expect(
          warnings.takeSummary(),
          'Build finished with 2 warnings: '
          'build.runner_legacy_registration ×1, '
          'build.runner_scene_delegate_replaced ×1',
        );
      },
    );

    test('compiles the migrated sources, or says why it cannot', () async {
      Future<List<String>> build(
        String appDelegate, {
        required bool usesMainStoryboard,
      }) async {
        compiled.clear();
        output.messages.clear();
        templateProject(appDelegate: appDelegate);
        final log = Log(output: output);
        await ProjectRunner(
          environmentValue: (_) => null,
          discover: discover,
          migrate: (sources) => UiSceneMigration.apply(
            sources,
            infoPlist: const {'UIMainStoryboardFile': 'Main'},
            outputDir: p.join(project.path, 'out'),
            files: fileSystem,
            paths: p.context,
          ),
          compile: (sources) async {
            compiled.add(sources);
            return '/out/Runner';
          },
          warnings: BuildWarnings(log),
          log: log,
        ).build(usesMainStoryboard: () => usesMainStoryboard);
        return compiled.single.swift;
      }

      final migrated = p.join(project.path, 'out', 'AppDelegate.swift');
      for (final usesMainStoryboard in [true, false]) {
        expect(
          await build(
            _legacyAppDelegate,
            usesMainStoryboard: usesMainStoryboard,
          ),
          contains(migrated),
        );
        expect(text(), contains('using the UIScene lifecycle'));
        expect(text(), isNot(contains('[build.runner_')));
      }

      const custom = '$_legacyAppDelegate// changed';
      expect(
        await build(custom, usesMainStoryboard: true),
        isNot(contains(migrated)),
      );
      expect(text(), contains('[build.runner_uiscene_migration]'));
      expect(text(), contains('https://flutter.dev/to/uiscene-migration'));

      // xcross's own scene delegate gives the app a scene.
      await build(custom, usesMainStoryboard: false);
      expect(text(), isNot(contains('[build.runner_uiscene_migration]')));
      expect(text(), contains('[build.runner_legacy_registration]'));
    });

    test('storyboard keeps project scene and registration', () async {
      templateProject(appDelegate: _legacyAppDelegate);
      write(
        'ios/Runner/SceneDelegate.swift',
        'class SceneDelegate: FlutterSceneDelegate { var x = 1 }',
      );
      expect(
        await runner().build(usesMainStoryboard: () => true),
        '/out/Runner',
      );
      expect(text(), isNot(contains('[build.runner_')));
      final support = ProjectRunnerBuilder.supportSource(
        registration: PluginRegistration.swiftPm,
      );
      expect(support, contains('@implementation GeneratedPluginRegistrant'));
      expect(support, isNot(contains('SceneDelegate')));
      expect(support, isNot(contains('willConnectToSession')));
    });

    test('firstErrors keeps marked lines, or the first lines', () {
      expect(ProjectRunner.firstErrors('a\n\nb\nc\nd'), ['a', 'b', 'c']);
      expect(ProjectRunner.firstErrors('x\ny: error: one\nz: error: two'), [
        'y: error: one',
        'z: error: two',
      ]);
      expect(
        ProjectRunner.firstErrors('e: error: ${'x' * 300}').single,
        hasLength(200),
      );
    });

    test('firstErrors preserves TbdLinkerDiagnostic guidance text', () {
      final tbdError =
          '${TbdLinkerDiagnostic.guidance('/sdk/bundle')}\n\n'
          'ld64.lld: error: could not load TAPI file at /sdk/UIKit.tbd: '
          'malformed file\n'
          '/sdk/UIKit.tbd:3:32: error: unknown architecture';
      final lines = ProjectRunner.firstErrors(tbdError);
      expect(
        lines.join('\n'),
        contains('The linker could not read a Darwin SDK text stub'),
      );
      expect(lines.join('\n'), contains('/sdk/bundle'));
      expect(lines.last, contains('ld64.lld: error: could not load TAPI file'));
    });
  });

  group('compiler and linker command lines', () {
    const deviceTarget = IosDeploymentTarget(
      '13.0',
      platform: IPhoneBuildPlatform(),
    );
    const simulatorTarget = IosDeploymentTarget(
      '16.0',
      platform: SimulatorBuildPlatform(),
    );

    test(
      'swiftc compiles Swift sources and links the Runner with all flags',
      () {
        final args = ProjectRunnerBuilder.swiftArguments(
          iosSdk: '/sdk/iPhoneOS.sdk',
          subframeworks: '/sdk/iPhoneOS.sdk/System/Library/SubFrameworks',
          resourceDir: '/swift',
          sources: ['/ios/Runner/AppDelegate.swift'],
          objects: ['/obj/0_Helper.o', '/obj/1_GeneratedRunnerSupport.o'],
          outputPath: '/out/Runner',
          deploymentTarget: deviceTarget,
          flutterSlice: '/engine/ios-arm64',
          moduleCache: '/cache',
          moduleName: 'Runner',
          ld64lld: '/ld64.lld',
          sdkVersion: '26.5',
          includeDirectories: ['/ios/Runner', '/out/support'],
          bridgingHeader: '/ios/Runner/Runner-Bridging-Header.h',
          isDebug: true,
          linkCpp: true,
          compilerRtIos: '/sdk/libclang_rt.ios.a',
          pluginsLibrary: '/plugins/libFlutterPluginsGenerated.dylib',
          pluginModulesDir: '/plugins/Modules',
          pluginFrameworkSearchPaths: ['/plugins/debug'],
          pluginModuleMapFiles: ['/plugins/c.modulemap'],
          nativeAssetFrameworks: ['/assets/sqlite3.framework'],
        );
        expect(args, containsAllInOrder(['-module-name', 'Runner']));
        expect(args, contains('-parse-as-library'));
        expect(args, containsAllInOrder(['-D', 'DEBUG', '-Xcc', '-DDEBUG=1']));
        expect(
          args,
          containsAllInOrder([
            '-F',
            '/sdk/iPhoneOS.sdk/System/Library/SubFrameworks',
          ]),
        );
        expect(
          args,
          containsAllInOrder([
            '-Xclang-linker',
            '-isysroot',
            '-Xclang-linker',
            '/sdk/iPhoneOS.sdk',
          ]),
        );
        expect(
          args,
          containsAllInOrder([
            '-import-objc-header',
            '/ios/Runner/Runner-Bridging-Header.h',
          ]),
        );
        expect(args, containsAllInOrder(['-F', '/engine/ios-arm64']));
        expect(args, containsAllInOrder(['-F', '/plugins/debug']));
        expect(args, containsAllInOrder(['-I', '/plugins/Modules']));
        expect(
          args,
          containsAllInOrder([
            '-Xcc',
            '-fmodule-map-file=/plugins/c.modulemap',
          ]),
        );
        expect(args, containsAllInOrder(['-Xcc', '-I/ios/Runner']));
        expect(args, containsAllInOrder(['-framework', 'Flutter']));
        expect(
          args,
          containsAllInOrder([
            '-Xlinker',
            '-rpath',
            '-Xlinker',
            '@executable_path/Frameworks',
          ]),
        );
        expect(args, containsAllInOrder(['-Xlinker', '-lc++']));
        expect(
          args,
          containsAllInOrder(['-Xlinker', '/sdk/libclang_rt.ios.a']),
        );
        expect(
          args,
          containsAllInOrder([
            '-Xlinker',
            '/plugins/libFlutterPluginsGenerated.dylib',
          ]),
        );
        expect(
          args,
          containsAllInOrder([
            '-Xlinker',
            '-needed_framework',
            '-Xlinker',
            'sqlite3',
          ]),
        );
        expect(
          args,
          containsAllInOrder([
            '/obj/0_Helper.o',
            '/obj/1_GeneratedRunnerSupport.o',
            '/ios/Runner/AppDelegate.swift',
            '-o',
            '/out/Runner',
          ]),
        );
        expect(args, isNot(contains('-application-extension')));
        expect(args, containsAllInOrder(['-target', deviceTarget.buildTriple]));
      },
    );

    test('a main.swift is not parsed as a library and Release omits DEBUG', () {
      final args = ProjectRunnerBuilder.swiftArguments(
        iosSdk: '/sdk',
        resourceDir: '/swift',
        sources: ['/ios/Runner/main.swift'],
        objects: const [],
        outputPath: '/out/Runner',
        deploymentTarget: deviceTarget,
        flutterSlice: '/slice',
        moduleCache: '/cache',
        moduleName: 'Runner',
        ld64lld: '/ld64.lld',
        sdkVersion: '26.5',
        includeDirectories: const [],
        parseAsLibrary: false,
      );
      expect(args, isNot(contains('-parse-as-library')));
      expect(args, isNot(contains('-import-objc-header')));
      expect(args, isNot(contains('DEBUG')));
      expect(args, isNot(contains('-DDEBUG=1')));
      expect(args, isNot(contains('-lc++')));
    });

    test(
      'clang compiles Objective-C with lld linker version, ARC, DEBUG, and plugin flags',
      () {
        final args = ProjectRunnerBuilder.objcCompileArguments(
          sourcePath: '/ios/Runner/Helper.m',
          objectPath: '/obj/0_Helper.o',
          iosSdk: '/sdk',
          subframeworks: '/sdk/System/Library/SubFrameworks',
          flutterSlice: '/slice',
          deploymentTarget: deviceTarget,
          includeDirectories: ['/ios/Runner', '/out/support'],
          isDebug: true,
          pluginFrameworkSearchPaths: ['/plugins/debug'],
          pluginModuleMapFiles: ['/plugins/c.modulemap'],
        );
        expect(
          args,
          containsAllInOrder(['-I', '/ios/Runner', '-I', '/out/support']),
        );
        expect(args, containsAllInOrder(['-F', '/plugins/debug']));
        expect(args, contains('-fmodule-map-file=/plugins/c.modulemap'));
        expect(args, contains('-DDEBUG=1'));
        expect(args, contains('-fobjc-arc'));
        expect(args, contains(lldCompatibleLinkerVersionFlag));
        expect(
          args,
          containsAllInOrder([
            '-c',
            '/ios/Runner/Helper.m',
            '-o',
            '/obj/0_Helper.o',
          ]),
        );
      },
    );

    test(
      'clang compiles .cpp without -fobjc-arc and Release omits -DDEBUG=1',
      () {
        final args = ProjectRunnerBuilder.objcCompileArguments(
          sourcePath: '/ios/Runner/Native.cpp',
          objectPath: '/obj/0_Native.o',
          iosSdk: '/sdk',
          subframeworks: '/sdk/System/Library/SubFrameworks',
          flutterSlice: '/slice',
          deploymentTarget: deviceTarget,
          includeDirectories: const ['/ios/Runner'],
        );
        expect(args, isNot(contains('-fobjc-arc')));
        expect(args, isNot(contains('-DDEBUG=1')));
        expect(args, contains(lldCompatibleLinkerVersionFlag));
      },
    );

    test(
      'an Objective-C-only Runner links objects, compiler-rt, and optional -lc++',
      () {
        final args = ProjectRunnerBuilder.objcLinkArguments(
          objects: ['/obj/0_main.o', '/obj/1_AppDelegate.o'],
          outputPath: '/out/Runner',
          iosSdk: '/sdk',
          flutterSlice: '/slice',
          subframeworks: '/sdk/SubFrameworks',
          sdkVersion: '26.5',
          deploymentTarget: deviceTarget,
          compilerRtIos: '/sdk/libclang_rt.ios.a',
          linkCpp: true,
          pluginsLibrary: '/plugins/lib.dylib',
          pluginFrameworkSearchPaths: ['/plugins/debug'],
        );
        expect(
          args,
          containsAllInOrder([
            '-o',
            '/out/Runner',
            '/obj/0_main.o',
            '/obj/1_AppDelegate.o',
            '/plugins/lib.dylib',
          ]),
        );
        expect(args, containsAllInOrder(['-F', '/plugins/debug']));
        expect(args, containsAllInOrder(['-framework', 'Flutter']));
        expect(
          args,
          containsAllInOrder([
            '-lobjc',
            '-lc',
            '-lc++',
            '/sdk/libclang_rt.ios.a',
          ]),
        );
        expect(
          args,
          containsAllInOrder(['-rpath', '@executable_path/Frameworks']),
        );
      },
    );

    test(
      'simulator target uses simulator triple, min-version flag, and linker platform',
      () {
        final objcArgs = ProjectRunnerBuilder.objcCompileArguments(
          sourcePath: '/ios/Runner/AppDelegate.m',
          objectPath: '/obj/0_AppDelegate.o',
          iosSdk: '/sim/iPhoneSimulator18.5.sdk',
          subframeworks:
              '/sim/iPhoneSimulator18.5.sdk/System/Library/SubFrameworks',
          flutterSlice: '/engine/ios-arm64-simulator',
          deploymentTarget: simulatorTarget,
          includeDirectories: const ['/ios/Runner'],
        );
        expect(
          objcArgs,
          containsAllInOrder(['-target', 'arm64-apple-ios16.0-simulator']),
        );
        expect(objcArgs, contains('-mios-simulator-version-min=16.0'));

        final swiftArgs = ProjectRunnerBuilder.swiftArguments(
          iosSdk: '/sim/iPhoneSimulator18.5.sdk',
          subframeworks:
              '/sim/iPhoneSimulator18.5.sdk/System/Library/SubFrameworks',
          resourceDir: '/swift',
          sources: const ['/ios/Runner/AppDelegate.swift'],
          objects: const [],
          outputPath: '/out/Runner',
          deploymentTarget: simulatorTarget,
          flutterSlice: '/engine/ios-arm64-simulator',
          moduleCache: '/cache',
          moduleName: 'Runner',
          ld64lld: '/ld64.lld',
          sdkVersion: '18.5',
          includeDirectories: const [],
          compilerRtIos: '/sdk/libclang_rt.iossim.a',
        );
        expect(
          swiftArgs,
          containsAllInOrder(['-target', 'arm64-apple-ios16.0-simulator']),
        );
        expect(
          swiftArgs,
          containsAllInOrder([
            '-Xlinker',
            '-platform_version',
            '-Xlinker',
            'ios-simulator',
            '-Xlinker',
            '16.0',
            '-Xlinker',
            '18.5',
          ]),
        );
        expect(
          swiftArgs,
          containsAllInOrder(['-Xlinker', '/sdk/libclang_rt.iossim.a']),
        );

        final linkArgs = ProjectRunnerBuilder.objcLinkArguments(
          objects: const ['/obj/0_main.o'],
          outputPath: '/out/Runner',
          iosSdk: '/sim/iPhoneSimulator18.5.sdk',
          flutterSlice: '/engine/ios-arm64-simulator',
          subframeworks:
              '/sim/iPhoneSimulator18.5.sdk/System/Library/SubFrameworks',
          sdkVersion: '18.5',
          deploymentTarget: simulatorTarget,
          compilerRtIos: '/sdk/libclang_rt.iossim.a',
        );
        expect(
          linkArgs,
          containsAllInOrder([
            '-platform_version',
            'ios-simulator',
            '16.0',
            '18.5',
          ]),
        );
        expect(linkArgs, contains('/sdk/libclang_rt.iossim.a'));
      },
    );
  });

  group('ProjectRunnerBuilder.build() orchestration', testOn: '!windows', () {
    late Directory sdkBundle;
    late Directory flutterXcframework;
    late Directory outputDir;

    setUp(() {
      sdkBundle = Directory(p.join(project.path, 'sdk-bundle'))..createSync();
      Directory(
        p.join(
          sdkBundle.path,
          'Developer',
          'Platforms',
          'iPhoneOS.platform',
          'Developer',
          'SDKs',
          'iPhoneOS18.5.sdk',
          'System',
          'Library',
          'Frameworks',
        ),
      ).createSync(recursive: true);
      Directory(
        p.join(
          sdkBundle.path,
          'Developer',
          'Platforms',
          'iPhoneSimulator.platform',
          'Developer',
          'SDKs',
          'iPhoneSimulator18.5.sdk',
          'System',
          'Library',
          'Frameworks',
        ),
      ).createSync(recursive: true);
      File(
          p.join(
            sdkBundle.path,
            'Developer',
            'Toolchains',
            'XcodeDefault.xctoolchain',
            'usr',
            'lib',
            'swift',
            'clang',
            'include',
            'stdarg.h',
          ),
        )
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('// stdarg');
      for (final rt in ['libclang_rt.ios.a', 'libclang_rt.iossim.a']) {
        File(
            p.join(
              sdkBundle.path,
              'Developer',
              'Toolchains',
              'XcodeDefault.xctoolchain',
              'usr',
              'lib',
              'clang',
              '17',
              'lib',
              'darwin',
              rt,
            ),
          )
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('rt');
      }
      flutterXcframework = Directory(
        p.join(project.path, 'Flutter.xcframework'),
      )..createSync();
      for (final slice in ['ios-arm64', 'ios-arm64_x86_64-simulator']) {
        Directory(
          p.join(flutterXcframework.path, slice, 'Flutter.framework'),
        ).createSync(recursive: true);
      }
      outputDir = Directory(p.join(project.path, 'out'));
    });

    test(
      'mixed Swift + main.m compiles main.m + support and passes -parse-as-library to swiftc',
      () async {
        write('ios/Runner/AppDelegate.swift', _templateAppDelegate);
        write('ios/Runner/main.m', 'int main() { return 0; }');
        write('ios/Runner/Bridge.mm', 'void cppFn() {}');
        final sources = discover();
        final invocations = <({String label, String exe, List<String> args})>[];

        final runtime = testIPhoneRuntime();
        final builder = ProjectRunnerBuilder.withSeams(
          runtime,
          resolveClang: (_) async => '/bin/clang',
          resolveLd64Lld: () async => '/bin/ld64.lld',
          locateSwiftc: () async => '/bin/swiftc',
          runChecked: (executable, arguments, {required label}) async {
            invocations.add((label: label, exe: executable, args: arguments));
            final outIndex = arguments.indexOf('-o');
            if (outIndex >= 0 && outIndex + 1 < arguments.length) {
              File(arguments[outIndex + 1])
                ..parent.createSync(recursive: true)
                ..writeAsStringSync('binary');
            }
          },
        );

        final result = await builder.build(
          sources: sources,
          sdk: DarwinSdk(sdkBundle.path),
          flutterXcframework: flutterXcframework.path,
          outputDir: outputDir.path,
          deploymentTarget: const IosDeploymentTarget(
            '15.0',
            platform: IPhoneBuildPlatform(),
          ),
          pluginsLibrary: '/plugins/libFlutterPluginsGenerated.dylib',
          pluginModulesDir: '/plugins/Modules',
          pluginFrameworkPaths: ['/plugins/debug/GoogleMaps.framework'],
          pluginModuleMapFiles: ['/plugins/maps.modulemap'],
        );

        expect(result, p.join(outputDir.path, 'Runner'));
        expect(
          File(
            p.join(outputDir.path, 'support', 'GeneratedPluginRegistrant.h'),
          ).existsSync(),
          isTrue,
        );
        expect(
          File(
            p.join(outputDir.path, 'support', 'GeneratedRunnerSupport.m'),
          ).existsSync(),
          isTrue,
        );

        final clangCalls = invocations
            .where((c) => c.label == 'clang')
            .toList();
        expect(
          clangCalls,
          hasLength(3),
        ); // Bridge.mm, main.m, GeneratedRunnerSupport.m
        for (final call in clangCalls) {
          expect(call.args, contains(lldCompatibleLinkerVersionFlag));
          expect(call.args, contains('-DDEBUG=1'));
          expect(call.args, containsAllInOrder(['-F', '/plugins/debug']));
          expect(
            call.args,
            contains('-fmodule-map-file=/plugins/maps.modulemap'),
          );
        }

        final swiftCall = invocations.singleWhere((c) => c.label == 'swiftc');
        expect(swiftCall.args, contains('-parse-as-library'));
        expect(
          swiftCall.args,
          containsAllInOrder(['-D', 'DEBUG', '-Xcc', '-DDEBUG=1']),
        );
        expect(swiftCall.args, containsAllInOrder(['-Xlinker', '-lc++']));
        expect(
          swiftCall.args,
          containsAllInOrder([
            '-Xlinker',
            p.join(
              sdkBundle.path,
              'Developer',
              'Toolchains',
              'XcodeDefault.xctoolchain',
              'usr',
              'lib',
              'clang',
              '17',
              'lib',
              'darwin',
              'libclang_rt.ios.a',
            ),
          ]),
        );
        expect(swiftCall.args, containsAllInOrder(['-F', '/plugins/debug']));
        expect(
          swiftCall.args,
          containsAllInOrder([
            '-Xcc',
            '-fmodule-map-file=/plugins/maps.modulemap',
          ]),
        );
      },
    );

    test('aligns the string table llvm-strip leaves in the Runner', () async {
      final binary = File(p.join(project.path, 'Stripped'))
        ..writeAsStringSync('linked');
      final builder = ProjectRunnerBuilder.withSeams(
        testIPhoneRuntime(),
        extractSymbols: (_, _) async => true,
        locateStrip: () async => '/bin/llvm-strip',
        runChecked: (_, _, {required label}) async =>
            binary.writeAsBytesSync(_misalignedExecutable()),
      );

      await builder.extractAndStrip(
        binary.path,
        p.join(project.path, 'Stripped.dSYM'),
      );

      final bytes = binary.readAsBytesSync();
      final offset = ByteData.sublistView(bytes).getUint32(120, Endian.little);
      expect(offset, 136);
      expect(
        String.fromCharCodes(bytes, offset, offset + 8),
        '\u0000a\u0000bcde\u0000',
      );
    });

    test(
      'ObjC-only build links with ld64.lld including compilerRtIos and -lc++',
      () async {
        write('ios/Runner/AppDelegate.m', '@implementation AppDelegate @end');
        write('ios/Runner/main.m', 'int main() { return 0; }');
        write('ios/Runner/Extra.cpp', 'int x() { return 1; }');
        final sources = discover();
        final invocations = <({String label, List<String> args})>[];

        final runtime = testIPhoneRuntime();
        final builder = ProjectRunnerBuilder.withSeams(
          runtime,
          resolveClang: (_) async => '/bin/clang',
          resolveLd64Lld: () async => '/bin/ld64.lld',
          runChecked: (executable, arguments, {required label}) async {
            invocations.add((label: label, args: arguments));
            final outIndex = arguments.indexOf('-o');
            if (outIndex >= 0 && outIndex + 1 < arguments.length) {
              File(arguments[outIndex + 1])
                ..parent.createSync(recursive: true)
                ..writeAsStringSync('binary');
            }
          },
        );

        final result = await builder.build(
          sources: sources,
          sdk: DarwinSdk(sdkBundle.path),
          flutterXcframework: flutterXcframework.path,
          outputDir: outputDir.path,
          deploymentTarget: const IosDeploymentTarget(
            '15.0',
            platform: IPhoneBuildPlatform(),
          ),
          pods: const FlutterPodArtifacts(
            products: PodProducts(
              libraries: ['libPod.a'],
              modulesDir: 'modules',
            ),
            registrant: 'libXcrossPodRegistrant.a',
            registration: PluginRegistration(['RegisterInstalledPods']),
            bundles: [],
            resources: [],
          ),
          buildMode: FlutterBuildMode.release,
        );

        expect(result, p.join(outputDir.path, 'Runner'));
        final linkCall = invocations.singleWhere((c) => c.label == 'ld64.lld');
        expect(linkCall.args, containsAll(['-lobjc', '-lSystem', '-lc++']));
        expect(
          linkCall.args,
          containsAllInOrder([
            'libXcrossPodRegistrant.a',
            'libPod.a',
            '-L',
            endsWith('iPhoneOS18.5.sdk/usr/lib/swift'),
            '-L',
            endsWith('XcodeDefault.xctoolchain/usr/lib/swift/iphoneos'),
          ]),
        );
        expect(
          linkCall.args,
          contains(
            p.join(
              sdkBundle.path,
              'Developer',
              'Toolchains',
              'XcodeDefault.xctoolchain',
              'usr',
              'lib',
              'clang',
              '17',
              'lib',
              'darwin',
              'libclang_rt.ios.a',
            ),
          ),
        );
        final clangCalls = invocations
            .where((c) => c.label == 'clang')
            .toList();
        expect(clangCalls.map((c) => c.args), everyElement(contains('-g')));
        expect(clangCalls.every((c) => !c.args.contains('-DDEBUG=1')), isTrue);
      },
    );

    test(
      'ObjC-only build wraps unknown-architecture TBD errors with guidance',
      () async {
        write('ios/Runner/main.m', 'int main() { return 0; }');
        final sources = discover();
        final runtime = testIPhoneRuntime();
        final builder = ProjectRunnerBuilder.withSeams(
          runtime,
          resolveClang: (_) async => '/bin/clang',
          resolveLd64Lld: () async => '/bin/ld64.lld',
          runChecked: (executable, arguments, {required label}) async {
            if (label == 'ld64.lld') {
              throw FlutterBuildError(
                'ld64.lld: error: could not load TAPI file at /sdk/UIKit.tbd: '
                'malformed file\n'
                '/sdk/UIKit.tbd:3:32: error: unknown architecture',
              );
            }
          },
        );

        await expectLater(
          builder.build(
            sources: sources,
            sdk: DarwinSdk(sdkBundle.path),
            flutterXcframework: flutterXcframework.path,
            outputDir: outputDir.path,
            deploymentTarget: const IosDeploymentTarget(
              '15.0',
              platform: IPhoneBuildPlatform(),
            ),
          ),
          throwsA(
            isA<FlutterBuildError>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('The linker could not read a Darwin SDK text stub'),
                contains(sdkBundle.path),
              ),
            ),
          ),
        );
      },
    );

    test('ObjC-only build without main.m throws a clear error', () async {
      write('ios/Runner/AppDelegate.m', '@implementation AppDelegate @end');
      final sources = discover();
      final runtime = testIPhoneRuntime();
      final builder = ProjectRunnerBuilder.withSeams(
        runtime,
        resolveClang: (_) async => '/bin/clang',
        resolveLd64Lld: () async => '/bin/ld64.lld',
        runChecked: (_, _, {required label}) async {},
      );

      await expectLater(
        builder.build(
          sources: sources,
          sdk: DarwinSdk(sdkBundle.path),
          flutterXcframework: flutterXcframework.path,
          outputDir: outputDir.path,
          deploymentTarget: const IosDeploymentTarget(
            '15.0',
            platform: IPhoneBuildPlatform(),
          ),
        ),
        throwsA(
          isA<FlutterBuildError>().having(
            (e) => e.message,
            'message',
            contains('has no main.m'),
          ),
        ),
      );
    });

    test(
      'simulator build resolves simulator SDK and libclang_rt.iossim.a',
      () async {
        write('ios/Runner/AppDelegate.swift', _templateAppDelegate);
        final sources = discover();
        final invocations = <({String label, List<String> args})>[];

        final host = LinuxHost(
          architecture: 'arm64',
          currentDirectory: Directory.current.path,
          temporaryDirectory: Directory.systemTemp.path,
        );
        final runtime = testFlutterRuntime(
          SimulatorFlutterTarget(SimulatorTarget(host)),
        );
        final builder = ProjectRunnerBuilder.withSeams(
          runtime,
          resolveClang: (_) async => '/bin/clang',
          resolveLd64Lld: () async => '/bin/ld64.lld',
          locateSwiftc: () async => '/bin/swiftc',
          runChecked: (executable, arguments, {required label}) async {
            invocations.add((label: label, args: arguments));
            final outIndex = arguments.indexOf('-o');
            if (outIndex >= 0 && outIndex + 1 < arguments.length) {
              File(arguments[outIndex + 1])
                ..parent.createSync(recursive: true)
                ..writeAsStringSync('binary');
            }
          },
        );

        await builder.build(
          sources: sources,
          sdk: DarwinSdk(sdkBundle.path),
          flutterXcframework: flutterXcframework.path,
          outputDir: outputDir.path,
          deploymentTarget: const IosDeploymentTarget(
            '16.0',
            platform: SimulatorBuildPlatform(),
          ),
        );

        final swiftCall = invocations.singleWhere((c) => c.label == 'swiftc');
        expect(
          swiftCall.args,
          containsAllInOrder(['-target', 'arm64-apple-ios16.0-simulator']),
        );
        expect(
          swiftCall.args,
          containsAllInOrder([
            '-platform_version',
            '-Xlinker',
            'ios-simulator',
          ]),
        );
        expect(
          swiftCall.args,
          containsAllInOrder([
            '-Xlinker',
            p.join(
              sdkBundle.path,
              'Developer',
              'Toolchains',
              'XcodeDefault.xctoolchain',
              'usr',
              'lib',
              'clang',
              '17',
              'lib',
              'darwin',
              'libclang_rt.iossim.a',
            ),
          ]),
        );
      },
    );

    test(
      'spills long clang, swiftc, and ld64.lld command lines through CommandLineSpiller',
      () async {
        write('ios/Runner/AppDelegate.swift', '@main class AppDelegate {}');
        write('ios/Runner/Extra.m', 'int extra(void) { return 0; }');
        final swiftSources = discover();

        final swiftRuntime = testIPhoneRuntime();
        final spiller = WindowsCommandLineSpiller.forFileSystem(
          fileSystem: swiftRuntime.host.fileSystem,
          paths: swiftRuntime.host.paths.context,
          threshold: 64,
        );
        final spilledRuntime = testIPhoneRuntime(commandLineSpiller: spiller);
        final swiftCalls = <({String label, List<String> args})>[];
        final swiftBuilder = ProjectRunnerBuilder.withSeams(
          spilledRuntime,
          locateSwiftc: () async => '/bin/swiftc',
          resolveClang: (_) async => '/bin/clang',
          resolveLd64Lld: () async => '/bin/ld64.lld',
          runChecked: (executable, arguments, {required label}) async {
            swiftCalls.add((label: label, args: arguments));
            final outIndex = arguments.indexOf('-o');
            if (outIndex >= 0 && outIndex + 1 < arguments.length) {
              File(arguments[outIndex + 1])
                ..parent.createSync(recursive: true)
                ..writeAsStringSync('binary');
            } else {
              // Combined swiftc args may have -o inside the response file.
              File(p.join(outputDir.path, 'Runner'))
                ..parent.createSync(recursive: true)
                ..writeAsStringSync('binary');
            }
          },
        );
        await swiftBuilder.build(
          sources: swiftSources,
          sdk: DarwinSdk(sdkBundle.path),
          flutterXcframework: flutterXcframework.path,
          outputDir: outputDir.path,
          deploymentTarget: const IosDeploymentTarget(
            '15.0',
            platform: IPhoneBuildPlatform(),
          ),
        );

        expect(swiftCalls.map((c) => c.label), ['clang', 'clang', 'swiftc']);
        for (final call in swiftCalls) {
          final rspArg = call.args.singleWhere((arg) => arg.startsWith('@'));
          expect(File(rspArg.substring(1)).existsSync(), isTrue);
        }

        // Objective-C only build also spills both clang and ld64.lld invocations.
        await Directory(
          p.join(project.path, 'ios', 'Runner'),
        ).delete(recursive: true);
        write('ios/Runner/main.m', 'int main() { return 0; }');
        final objcSources = discover();
        final objcCalls = <({String label, List<String> args})>[];
        final objcBuilder = ProjectRunnerBuilder.withSeams(
          spilledRuntime,
          resolveClang: (_) async => '/bin/clang',
          resolveLd64Lld: () async => '/bin/ld64.lld',
          runChecked: (executable, arguments, {required label}) async {
            objcCalls.add((label: label, args: arguments));
            File(p.join(outputDir.path, 'Runner'))
              ..parent.createSync(recursive: true)
              ..writeAsStringSync('binary');
          },
        );
        await objcBuilder.build(
          sources: objcSources,
          sdk: DarwinSdk(sdkBundle.path),
          flutterXcframework: flutterXcframework.path,
          outputDir: outputDir.path,
          deploymentTarget: const IosDeploymentTarget(
            '15.0',
            platform: IPhoneBuildPlatform(),
          ),
        );

        expect(objcCalls.map((c) => c.label), ['clang', 'clang', 'ld64.lld']);
        for (final call in objcCalls) {
          final rspArg = call.args.singleWhere((arg) => arg.startsWith('@'));
          expect(File(rspArg.substring(1)).existsSync(), isTrue);
        }
      },
    );
  });

  group('xcross support code', () {
    test('the registrant forwards to the plugins library', () {
      final withPlugins = ProjectRunnerBuilder.supportSource(
        registration: PluginRegistration.swiftPm,
      );
      expect(
        withPlugins,
        contains(
          [
            'extern void RegisterGeneratedPlugins',
            '(NSObject<FlutterPluginRegistry>* registry);',
          ].join(),
        ),
      );
      expect(withPlugins, contains('  RegisterGeneratedPlugins(registry);'));
      expect(
        withPlugins,
        contains('@implementation GeneratedPluginRegistrant'),
      );
      final without = ProjectRunnerBuilder.supportSource(
        registration: PluginRegistration.empty,
      );
      expect(without, isNot(contains('RegisterGeneratedPlugins')));
      expect(without, contains('@implementation GeneratedPluginRegistrant'));
      expect(
        ProjectRunnerBuilder.registrantHeader,
        contains('+ (void)registerWithRegistry:'),
      );
    });

    test(
      'the generated scene delegate creates the window, logs first frame, and registers legacy plugins after attaching window',
      () {
        final source = ProjectRunnerBuilder.supportSource(
          registration: PluginRegistration.swiftPm,
          sceneDelegateClass: 'SceneDelegate',
        );
        expect(
          source,
          contains('@interface SceneDelegate : FlutterSceneDelegate'),
        );
        expect(source, contains('@implementation SceneDelegate\n'));
        expect(source, contains('[Runner] first Flutter frame rendered'));
        expect(
          source,
          contains('window.rootViewController = flutterViewController;'),
        );
        final windowAttachIndex = source.indexOf('self.window = window;');
        final legacyRegisterIndex = source.indexOf(
          '[GeneratedPluginRegistrant registerWithRegistry:flutterViewController.engine];',
        );
        expect(windowAttachIndex, greaterThan(0));
        expect(legacyRegisterIndex, greaterThan(windowAttachIndex));
      },
    );
  });
}

/// dart:io-backed host file system for this test.
@internal
final class RunnerTestFileSystem implements HostFileSystemInterface {
  const RunnerTestFileSystem();

  @override
  File file(String path) => File(path);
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

/// An unsigned `MH_EXECUTE` whose string table starts at 132 and ends the
/// file with a single NUL, so it can only be aligned by growing the file.
Uint8List _misalignedExecutable() {
  final bytes = Uint8List(140);
  final data = ByteData.sublistView(bytes);
  void u32(int at, int value) => data.setUint32(at, value, Endian.little);
  u32(0, 0xfeedfacf);
  u32(4, 0x0100000c); // CPU_TYPE_ARM64
  u32(12, 2); // MH_EXECUTE
  u32(16, 2); // ncmds
  u32(20, 96); // sizeofcmds
  u32(32, 0x19); // LC_SEGMENT_64
  u32(36, 72);
  bytes.setAll(40, '__LINKEDIT'.codeUnits);
  data
    ..setUint64(64, 0x4000, Endian.little) // vmsize
    ..setUint64(72, 128, Endian.little) // fileoff
    ..setUint64(80, 12, Endian.little); // filesize
  u32(104, 0x2); // LC_SYMTAB
  u32(108, 24);
  u32(120, 132); // stroff
  u32(124, 8); // strsize
  bytes.setAll(132, '\u0000a\u0000bcde\u0000'.codeUnits);
  return bytes;
}
