// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/build/project_runner_sources.dart';
import 'package:xcross/src/shared/flutter/build/ui_scene_migration.dart';

import '../../support/test_file_system.dart';

const _swift = '''
import Flutter
import UIKit

@main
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

const _migratedSwift = '''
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

const _swiftRegistrant = '''
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterPluginRegistrant {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    pluginRegistrant = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func register(with registry: any FlutterPluginRegistry) {
    GeneratedPluginRegistrant.register(with: registry)
  }
}
''';

const _objcHeader = '''
#import <Flutter/Flutter.h>
#import <UIKit/UIKit.h>

@interface AppDelegate : FlutterAppDelegate

@end
''';

const _objc = '''
#import "AppDelegate.h"
#import "GeneratedPluginRegistrant.h"

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
  [GeneratedPluginRegistrant registerWithRegistry:self];
  // Override point for customization after application launch.
  return [super application:application didFinishLaunchingWithOptions:launchOptions];
}

@end
''';

const _migratedObjc = '''
#import "AppDelegate.h"
#import "GeneratedPluginRegistrant.h"

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
  // Override point for customization after application launch.
  return [super application:application didFinishLaunchingWithOptions:launchOptions];
}

- (void)didInitializeImplicitFlutterEngine:(NSObject<FlutterImplicitEngineBridge>*)engineBridge {
  [GeneratedPluginRegistrant registerWithRegistry:engineBridge.pluginRegistry];
}

@end
''';

void main() {
  late Directory root;
  late String runner;
  late String output;

  setUp(() {
    root = Directory.systemTemp.createTempSync('xcross_uiscene_');
    runner = p.join(root.path, 'ios', 'Runner');
    output = p.join(root.path, 'out');
    Directory(runner).createSync(recursive: true);
  });
  tearDown(() => root.deleteSync(recursive: true));

  String write(String name, String contents) {
    final path = p.join(runner, name);
    File(path).writeAsStringSync(contents);
    return path;
  }

  ProjectRunnerSources sources({
    List<String> swift = const [],
    List<String> objc = const [],
  }) => ProjectRunnerSources(
    swift: swift,
    objc: objc,
    headerDirectories: [runner],
    moduleName: 'Runner',
    usesImplicitEngine: false,
    registersPluginsAtLaunch: true,
    sceneDelegateHasCode: false,
    definesSceneDelegateClass: false,
  );

  Future<UiSceneMigration?> apply(
    ProjectRunnerSources sources, {
    Map<String, Object?>? infoPlist = const {'UIMainStoryboardFile': 'Main'},
  }) => UiSceneMigration.apply(
    sources,
    infoPlist: infoPlist,
    outputDir: output,
    files: const IoFileSystem(),
    paths: p.context,
  );

  test(
    'migrates every Swift template and leaves the project as it is',
    () async {
      for (final template in [
        _swift,
        _swift.replaceFirst('@main', '@UIApplicationMain'),
        for (final entry in ['@main', '@UIApplicationMain'])
          _swift
              .replaceFirst(
                'import Flutter\nimport UIKit',
                'import UIKit\nimport Flutter',
              )
              .replaceFirst('@main', entry),
        _swiftRegistrant,
        _swift.replaceAll('\n', '\r\n'),
        '\n${_swift.trim()}',
      ]) {
        final original = write('AppDelegate.swift', template);
        final other = write('Other.swift', '');
        final result = await apply(sources(swift: [other, original]));
        expect(result!.isMigrated, isTrue, reason: template);
        expect(result.sources.usesImplicitEngine, isTrue);
        expect(result.sources.registersPluginsAtLaunch, isFalse);
        expect(result.sources.headerDirectories, [runner]);
        final migrated = p.join(output, 'AppDelegate.swift');
        expect(result.sources.swift, [other, migrated]);
        expect(File(migrated).readAsStringSync(), _migratedSwift);
        expect(File(original).readAsStringSync(), template);
      }
    },
  );

  test('migrates the Objective-C template with its header', () async {
    final header = write('AppDelegate.h', _objcHeader);
    final original = write('AppDelegate.m', _objc);
    final main = write('main.m', '');
    final result = await apply(sources(objc: [original, main]));
    expect(result!.isMigrated, isTrue);
    expect(result.sources.objc, [p.join(output, 'AppDelegate.m'), main]);
    expect(
      File(p.join(output, 'AppDelegate.m')).readAsStringSync(),
      _migratedObjc,
    );
    expect(
      File(p.join(output, 'AppDelegate.h')).readAsStringSync(),
      _objcHeader.replaceFirst(
        'FlutterAppDelegate',
        'FlutterAppDelegate <FlutterImplicitEngineDelegate>',
      ),
    );
    expect(File(original).readAsStringSync(), _objc);
    expect(File(header).readAsStringSync(), _objcHeader);

    write('AppDelegate.h', '$_objcHeader// changed\n');
    expect((await apply(sources(objc: [original])))!.isMigrated, isFalse);
  });

  test('a project that differs from the template is not migrated', () async {
    final custom = write('AppDelegate.swift', '$_swift// changed\n');
    final project = sources(swift: [custom]);
    final result = await apply(project);
    expect(result!.isMigrated, isFalse);
    expect(result.sources, same(project));

    final template = sources(swift: [write('AppDelegate.swift', _swift)]);
    for (final infoPlist in [
      <String, Object?>{},
      {'UIMainStoryboardFile': 'Custom'},
    ]) {
      final result = await apply(template, infoPlist: infoPlist);
      expect(result!.isMigrated, isFalse);
    }
    expect((await apply(sources()))!.isMigrated, isFalse);
    expect(Directory(output).existsSync(), isFalse);
  });

  test('declared, disabled and missing scenes need no migration', () async {
    final project = sources(swift: [write('AppDelegate.swift', _swift)]);
    for (final infoPlist in [
      null,
      {'UIMainStoryboardFile': 'Main', 'UIApplicationSceneManifest': true},
      {'UIMainStoryboardFile': 'Main', '_UIApplicationSceneManifest': true},
    ]) {
      expect(await apply(project, infoPlist: infoPlist), isNull);
    }
  });

  test('only an engine with the implicit engine API is supported', () {
    final xcframework = p.join(root.path, 'Flutter.xcframework');
    bool isSupported() => UiSceneMigration.isSupported(
      xcframework,
      files: const IoFileSystem(),
      paths: p.context,
    );

    expect(isSupported(), isFalse);
    File(p.join(xcframework, 'Info.plist'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('');
    expect(isSupported(), isFalse);
    final header =
        File(
            p.join(
              xcframework,
              'ios-arm64',
              'Flutter.framework',
              'Headers',
              'FlutterEngine.h',
            ),
          )
          ..parent.createSync(recursive: true)
          // Flutter 3.35 has FlutterSceneDelegate, but not the protocol.
          ..writeAsStringSync('@interface FlutterSceneDelegate : UIResponder');
    expect(isSupported(), isFalse);
    header.writeAsStringSync('@protocol FlutterImplicitEngineDelegate\n');
    expect(isSupported(), isTrue);
  });

  test('the environment wins over pubspec.yaml, and the default is on', () {
    expect(UiSceneMigration.isEnabled(), isTrue);
    expect(UiSceneMigration.isEnabled(manifest: false), isFalse);
    expect(UiSceneMigration.isEnabled(environment: 'false'), isFalse);
    expect(
      UiSceneMigration.isEnabled(environment: 'True', manifest: false),
      isTrue,
    );
  });
}
