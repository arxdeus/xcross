// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:test/test.dart';
import 'package:xcross/src/shared/compose/build/objc_runner_builder.dart';
import 'package:xcross/src/shared/compose/project/kmp_project.dart';

const _project = KmpProject(
  root: '/tmp/project',
  modulePath: '/tmp/project/shared',
  moduleName: 'shared',
  baseName: 'Shared',
  entryKind: KmpEntryKind.runnableApp,
  bundleId: 'dev.example.shared',
  appName: 'Example',
  entryClass: 'AppKt',
  entrySelector: 'RootViewController',
);

void main() {
  group('ObjC runner scene lifecycle (#184)', () {
    final source = ObjcRunnerBuilder.source(_project);

    test('declares XcrossSceneDelegate that builds the window', () {
      expect(
        source,
        contains(
          '@interface XcrossSceneDelegate : UIResponder <UIWindowSceneDelegate>',
        ),
      );
      expect(source, contains('willConnectToSession:'));
      expect(source, contains('[scene isKindOfClass:[UIWindowScene class]]'));
      expect(
        source,
        contains(
          '[[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene]',
        ),
      );
    });

    test('app delegate vends a scene configuration', () {
      expect(source, contains('configurationForConnectingSceneSession:'));
      expect(
        source,
        contains(
          'initWithName:@"Default Configuration" '
          'sessionRole:connectingSceneSession.role',
        ),
      );
      expect(
        source,
        contains('config.delegateClass = [XcrossSceneDelegate class];'),
      );
      expect(source, contains('config.sceneClass = [UIWindowScene class];'));
    });

    test('only overrides the application session role', () {
      expect(
        source,
        contains(
          '[connectingSceneSession.role '
          'isEqualToString:UIWindowSceneSessionRoleApplication]',
        ),
      );
      expect(source, contains('return connectingSceneSession.configuration;'));
    });

    test('keeps the legacy window path without a scene manifest', () {
      expect(
        source,
        contains(
          'objectForInfoDictionaryKey:@"UIApplicationSceneManifest"] != nil',
        ),
      );
      expect(
        source,
        contains(
          '[[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]]',
        ),
      );
    });

    test('substitutes entry point and colours the window', () {
      expect(source, contains('[SharedAppKt RootViewController]'));
      expect(source, contains('#import <Shared/Shared.h>'));
      expect(
        source,
        contains('window.backgroundColor = [UIColor systemBackgroundColor];'),
      );
      expect(
        source,
        contains(
          'UIApplicationMain(argc, argv, nil, '
          'NSStringFromClass([AppDelegate class]))',
        ),
      );
    });
  });
}
