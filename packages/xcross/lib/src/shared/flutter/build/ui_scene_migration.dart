// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';
import 'package:xcross/src/shared/flutter/build/project_runner_sources.dart';

/// Flutter's migration of older projects to the UIScene lifecycle, without
/// which iOS 27 does not launch an app built with its SDK (TN3187).
///
/// `flutter build ios` rewrites `AppDelegate` and `Info.plist` when both still
/// match the template (`UISceneMigration` in flutter_tools). This makes the
/// same changes for the build only and leaves the project as it is.
@internal
@immutable
final class UiSceneMigration {
  const UiSceneMigration._({required this.sources, required this.isMigrated});

  /// The Runner sources to compile, with the new `AppDelegate` if migrated.
  final ProjectRunnerSources sources;

  /// False when the project differs from the template, so only its author can
  /// migrate it.
  final bool isMigrated;

  /// The engine's own scene delegate, which needs no class in the project.
  static const delegateClass = 'FlutterSceneDelegate';

  /// The storyboard Flutter requires before migrating.
  static const storyboard = 'Main';

  /// Turns the migration off, as in flutter_tools.
  static const environmentKey = 'FLUTTER_UISCENE_MIGRATION';

  /// Whether Flutter would migrate at all: [environment] (the value of
  /// [environmentKey]) wins over [manifest] (`enable-uiscene-migration` under
  /// `flutter: config:` in pubspec.yaml).
  static bool isEnabled({String? environment, bool? manifest}) =>
      environment == null
      ? manifest ?? true
      : environment.toLowerCase() == 'true';

  /// Whether the engine in [xcframework] has the API the new `AppDelegate`
  /// uses. Flutter 3.38 added it, and older versions do not migrate.
  static bool isSupported(
    String xcframework, {
    required HostFileSystemInterface files,
    required p.Context paths,
  }) {
    final root = files.directory(xcframework);
    if (!root.existsSync()) return false;
    for (final slice in root.listSync().whereType<Directory>()) {
      final headers = files.directory(
        paths.join(slice.path, 'Flutter.framework', 'Headers'),
      );
      if (!headers.existsSync()) continue;
      return headers.listSync().whereType<File>().any(
        (header) =>
            header.path.endsWith('.h') &&
            header.readAsStringSync().contains(
              '@protocol FlutterImplicitEngineDelegate',
            ),
      );
    }
    return false;
  }

  /// Migrates [sources] into [outputDir], or returns null when the app already
  /// declares its scenes in [infoPlist] or has none to migrate.
  static Future<UiSceneMigration?> apply(
    ProjectRunnerSources sources, {
    required InfoPlistDict? infoPlist,
    required String outputDir,
    required HostFileSystemInterface files,
    required p.Context paths,
  }) async {
    // Flutter's guide disables scenes by prefixing the key with `_`, so any
    // spelling of it counts as the author's decision.
    if (infoPlist == null ||
        infoPlist.keys.any((k) => k.contains('UIApplicationSceneManifest'))) {
      return null;
    }
    final migrated = infoPlist['UIMainStoryboardFile'] == storyboard
        ? await _migrateAppDelegate(
            sources,
            outputDir: outputDir,
            files: files,
            paths: paths,
          )
        : null;
    return UiSceneMigration._(
      sources: migrated ?? sources,
      isMigrated: migrated != null,
    );
  }

  static Future<ProjectRunnerSources?> _migrateAppDelegate(
    ProjectRunnerSources sources, {
    required String outputDir,
    required HostFileSystemInterface files,
    required p.Context paths,
  }) async {
    Future<String?> read(String path) async {
      final file = files.file(path);
      if (!file.existsSync()) return null;
      // Git may check the template out with CRLF on Windows.
      return (await file.readAsString()).replaceAll('\r\n', '\n').trim();
    }

    Future<String> write(String name, String contents) async {
      final file = files.file(paths.join(outputDir, name));
      await file.parent.create(recursive: true);
      await file.writeAsString(contents);
      return file.path;
    }

    String? named(List<String> candidates, String name) =>
        candidates.where((file) => paths.basename(file) == name).firstOrNull;

    if (named(sources.swift, 'AppDelegate.swift') case final original?) {
      if (!_swiftTemplates.contains(await read(original))) return null;
      return sources.withAppDelegate(
        original,
        await write('AppDelegate.swift', _migratedSwift),
      );
    }
    if (named(sources.objc, 'AppDelegate.m') case final original?) {
      final header = paths.setExtension(original, '.h');
      if (await read(original) != _objcTemplate.trim() ||
          await read(header) != _objcHeader('').trim()) {
        return null;
      }
      await write(
        'AppDelegate.h',
        _objcHeader(' <FlutterImplicitEngineDelegate>'),
      );
      return sources.withAppDelegate(
        original,
        await write('AppDelegate.m', _migratedObjc),
      );
    }
    return null;
  }

  static const _swiftLaunch = '''
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
''';
  static const _swiftReturn = '''
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
''';

  /// Every `AppDelegate.swift` Flutter's templates shipped before UIScene.
  static final Set<String> _swiftTemplates = {
    for (final imports in const [
      'import Flutter\nimport UIKit',
      'import UIKit\nimport Flutter',
    ])
      for (final entry in const ['@main', '@UIApplicationMain'])
        '''
$imports

$entry
@objc class AppDelegate: FlutterAppDelegate {
$_swiftLaunch    GeneratedPluginRegistrant.register(with: self)
$_swiftReturn}''',
    '''
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterPluginRegistrant {
$_swiftLaunch    pluginRegistrant = self
$_swiftReturn
  func register(with registry: any FlutterPluginRegistry) {
    GeneratedPluginRegistrant.register(with: registry)
  }
}''',
  };

  static const _migratedSwift =
      '''
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
$_swiftLaunch$_swiftReturn
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
''';

  static String _objcHeader(String protocols) =>
      '''
#import <Flutter/Flutter.h>
#import <UIKit/UIKit.h>

@interface AppDelegate : FlutterAppDelegate$protocols

@end
''';

  static const _objcStart = '''
#import "AppDelegate.h"
#import "GeneratedPluginRegistrant.h"

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
''';
  static const _objcReturn = '''
  // Override point for customization after application launch.
  return [super application:application didFinishLaunchingWithOptions:launchOptions];
}
''';
  static const _objcTemplate =
      '''
$_objcStart  [GeneratedPluginRegistrant registerWithRegistry:self];
$_objcReturn
@end
''';
  static const _migratedObjc =
      '''
$_objcStart$_objcReturn
- (void)didInitializeImplicitFlutterEngine:(NSObject<FlutterImplicitEngineBridge>*)engineBridge {
  [GeneratedPluginRegistrant registerWithRegistry:engineBridge.pluginRegistry];
}

@end
''';
}
