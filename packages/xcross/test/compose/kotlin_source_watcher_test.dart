// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@TestOn('!windows')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/compose_platforms.dart';

void main() {
  late ComposeTestSession session;
  setUp(() {
    session = createComposeTestSession();
  });
  tearDown(() => session.dispose());
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('xcross_kt_watch'));
  tearDown(() => root.deleteSync(recursive: true));

  File write(String relative, String contents) {
    final file = File(p.join(root.path, relative))
      ..createSync(recursive: true)
      ..writeAsStringSync(contents);
    return file;
  }

  test('collects Kotlin and Gradle sources', () {
    write('shared/src/commonMain/kotlin/App.kt', 'fun main() {}');
    write('shared/build.gradle.kts', 'plugins {}');
    write('gradle/libs.versions.toml', '[versions]');
    write('README.md', 'not a source');

    final names = session
        .fixtureSourceWatcher(root.path)
        .sourceFiles()
        .map(p.basename)
        .toSet();

    expect(names, contains('App.kt'));
    expect(names, contains('build.gradle.kts'));
    expect(names, contains('libs.versions.toml'));
    expect(names, isNot(contains('README.md')));
  });

  test('collects Swift host sources so new imports trigger a rebuild', () {
    write('iosApp/iosApp/ContentView.swift', 'import SwiftUI');
    final names = session
        .fixtureSourceWatcher(root.path)
        .sourceFiles()
        .map(p.basename);
    expect(names, contains('ContentView.swift'));
  });

  test('ignores Swift files discovery never compiles', () {
    // A `pod install`, an edited test target or an Xcode preview cannot
    // change the app xcross builds, so they must not cost a rebuild.
    write('iosApp/iosApp/ContentView.swift', 'import SwiftUI');
    write('iosApp/Pods/Alamofire/Source/AF.swift', 'import Foundation');
    write('iosApp/Carthage/Build/Lib.swift', 'import Foundation');
    write('iosApp/iosAppTests/AppTests.swift', 'import XCTest');
    write('iosApp/iosAppUITests/UITests.swift', 'import XCTest');
    write('iosApp/iosApp/Preview Content/Preview.swift', 'import SwiftUI');
    write('shared/src/iosMain/Stray.swift', 'import Foundation');

    final names = session
        .fixtureSourceWatcher(root.path)
        .sourceFiles()
        .where((path) => path.endsWith('.swift'))
        .map(p.basename)
        .toList();

    expect(names, ['ContentView.swift']);
  });

  test('collects the Swift sources of a nested iosApp host (#183)', () {
    write('app/iosApp/iosApp/iOSApp.swift', 'import SwiftUI');
    write('app/iosApp/iosAppTests/AppTests.swift', 'import XCTest');
    write('app/shared/src/iosMain/Stray.swift', 'import Foundation');

    final names = session
        .fixtureSourceWatcher(root.path)
        .sourceFiles()
        .where((path) => path.endsWith('.swift'))
        .map(p.basename)
        .toList();

    expect(names, ['iOSApp.swift']);
  });

  test('watches a configured iOS app folder, even outside the root', () {
    final project = p.join(root.path, 'project');
    write('project/settings.gradle.kts', '');
    write('project/iosApp/App.swift', 'import SwiftUI');
    write('ios/App/MobileApp.swift', 'import SwiftUI');
    write('ios/App.xcodeproj/project.pbxproj', '{}');
    write('ios/AppTests/T.swift', 'import XCTest');

    final names = session
        .fixtureSourceWatcher(project, iosAppDir: '../ios')
        .sourceFiles()
        .map(p.basename)
        .toList();

    expect(
      names,
      unorderedEquals([
        'settings.gradle.kts',
        'MobileApp.swift',
        'project.pbxproj',
      ]),
    );
  });

  test('a missing configured folder watches no Swift sources', () {
    write('iosApp/App.swift', 'import SwiftUI');
    final names = session
        .fixtureSourceWatcher(root.path, iosAppDir: 'missing')
        .sourceFiles()
        .where((path) => path.endsWith('.swift'));
    expect(names, isEmpty);
  });

  test('watches the Swift package declarations of the Xcode project', () {
    write('iosApp/iosApp.xcodeproj/project.pbxproj', '{}');
    write(
      'iosApp/iosApp.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/'
          'Package.resolved',
      '{}',
    );
    write('iosApp/iosApp.xcodeproj/xcuserdata/me.xcuserdatad/x.plist', '');

    final names = session
        .fixtureSourceWatcher(root.path)
        .sourceFiles()
        .map(p.basename)
        .toSet();
    expect(names, {'project.pbxproj', 'Package.resolved'});
  });

  test('watches exactly the Swift sources of the Xcode app target', () {
    write('iosApp/iosApp/iOSApp.swift', 'import SwiftUI');
    write('iosApp/iosApp/Unlisted.swift', 'import SwiftUI');
    write('SharedSwift/Ext.swift', 'import Foundation');
    write('iosApp/build/Generated.swift', 'import Foundation');
    write('iosApp/.build/checkouts/x/Example.swift', 'import Foundation');
    write('iosApp/iosApp.xcodeproj/project.pbxproj', r'''
// !$*UTF8*$!
{
	objects = {
		P1 = {isa = PBXProject; targets = (T1);};
		F1 = {isa = PBXFileReference; path = iosApp/iOSApp.swift; sourceTree = SOURCE_ROOT;};
		F2 = {isa = PBXFileReference; path = ../SharedSwift/Ext.swift; sourceTree = SOURCE_ROOT;};
		F3 = {isa = PBXFileReference; path = build/Generated.swift; sourceTree = SOURCE_ROOT;};
		B1 = {isa = PBXBuildFile; fileRef = F1;};
		B2 = {isa = PBXBuildFile; fileRef = F2;};
		B3 = {isa = PBXBuildFile; fileRef = F3;};
		S1 = {isa = PBXSourcesBuildPhase; files = (B1, B2, B3);};
		T1 = {isa = PBXNativeTarget; name = iosApp; productType = "com.apple.product-type.application"; buildPhases = (S1);};
	};
	rootObject = P1;
}
''');
    final names = session
        .fixtureSourceWatcher(root.path)
        .sourceFiles()
        .map(p.basename)
        .toSet();
    expect(
      names,
      containsAll(['iOSApp.swift', 'Ext.swift', 'Generated.swift']),
    );
    expect(names, isNot(contains('Unlisted.swift')));
    expect(names, isNot(contains('Example.swift')));
  });

  test('ignores build output directories', () {
    write('shared/src/commonMain/kotlin/App.kt', 'fun main() {}');
    // Gradle rewrites these on every build; treating them as sources would
    // make every check report a change and trigger endless rebuilds.
    write('build/generated/Generated.kt', 'generated');
    write('shared/build/tmp/Other.kt', 'generated');
    write('.gradle/cache.properties', 'x=1');

    final files = session.fixtureSourceWatcher(root.path).sourceFiles();

    expect(files, hasLength(1));
    expect(p.basename(files.single), 'App.kt');
  });

  test('detects edits, additions, and deletions', () {
    final app = write('shared/src/App.kt', 'fun main() {}');
    final watcher = session.fixtureSourceWatcher(root.path)..snapshot();

    expect(watcher.changedFiles(), isEmpty);

    app.writeAsStringSync('fun main() { println("hi") }');
    expect(watcher.changedFiles().map(p.basename), ['App.kt']);
    expect(watcher.changedFiles(), isEmpty, reason: 'baseline advanced');

    write('shared/src/Extra.kt', 'val x = 1');
    expect(watcher.changedFiles().map(p.basename), ['Extra.kt']);

    app.deleteSync();
    expect(watcher.changedFiles().map(p.basename), ['App.kt']);
    expect(watcher.changedFiles(), isEmpty);
  });

  test('rewriting identical content is not a change', () {
    final app = write('shared/src/App.kt', 'fun main() {}');
    final watcher = session.fixtureSourceWatcher(root.path)..snapshot();

    // Editors and formatters rewrite files wholesale, which bumps mtime
    // without changing content; a rebuild here costs ~2 minutes.
    app.writeAsStringSync('fun main() {}');

    expect(watcher.changedFiles(), isEmpty);
  });

  test('invalidate forces the next check to report a change again', () {
    final app = write('shared/src/App.kt', 'fun main() {}');
    final watcher = session.fixtureSourceWatcher(root.path)..snapshot();
    app.writeAsStringSync('broken');
    final changed = watcher.changedFiles();
    expect(changed, isNotEmpty);

    // After a failed build the baseline has already advanced, so without
    // invalidate a retry would report "no changes" and skip the rebuild.
    watcher.invalidate(changed);

    expect(watcher.changedFiles().map(p.basename), ['App.kt']);
  });

  test('hasChanges reports the same signal as changedFiles', () {
    final app = write('shared/src/App.kt', 'fun main() {}');
    final watcher = session.fixtureSourceWatcher(root.path)..snapshot();

    expect(watcher.hasChanges(), isFalse);
    app.writeAsStringSync('fun main() { }');
    expect(watcher.hasChanges(), isTrue);
    expect(watcher.hasChanges(), isFalse);
  });

  test('a missing project root yields no sources instead of throwing', () {
    final watcher = session.fixtureSourceWatcher(p.join(root.path, 'nope'))
      ..snapshot();
    expect(watcher.sourceFiles(), isEmpty);
    expect(watcher.changedFiles(), isEmpty);
  });
}
