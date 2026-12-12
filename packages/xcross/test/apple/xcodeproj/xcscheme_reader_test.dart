// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/xcodeproj/xcscheme_reader.dart';
import 'package:xcross/src/shared/errors/errors.dart';

import '../support/native_test_file_system.dart';

void main() {
  group('XcschemeReader', () {
    test('extracts build entries, runnable, and custom configurations', () {
      const xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7">
   <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="NO">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting="NO"
            buildForRunning="YES"
            buildForProfiling="YES"
            buildForArchiving="YES"
            buildForAnalyzing="YES">
            <BuildableReference
               BuildableIdentifier="primary"
               BlueprintIdentifier="TARGET_CORE"
               BuildableName="libCore.a"
               BlueprintName="Core"
               ReferencedContainer="container:Packages/Core.xcodeproj"/>
         </BuildActionEntry>
         <BuildActionEntry
            buildForTesting="YES"
            buildForRunning="NO"
            buildForProfiling="NO"
            buildForArchiving="NO"
            buildForAnalyzing="NO">
            <BuildableReference
               BuildableIdentifier="primary"
               BlueprintIdentifier="TARGET_TESTS"
               BuildableName="AppTests.xctest"
               BlueprintName="AppTests"
               ReferencedContainer="container:MyApp.xcodeproj"/>
         </BuildActionEntry>
         <BuildActionEntry
            buildForTesting="YES"
            buildForRunning="YES"
            buildForProfiling="YES"
            buildForArchiving="YES"
            buildForAnalyzing="YES">
            <BuildableReference
               BuildableIdentifier="primary"
               BlueprintIdentifier="TARGET_APP"
               BuildableName="MyApp.app"
               BlueprintName="MyApp"
               ReferencedContainer="container:MyApp.xcodeproj"/>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration="Testing"/>
   <LaunchAction buildConfiguration="Staging">
      <BuildableProductRunnable runnableDebuggingMode="0">
         <BuildableReference
            BuildableIdentifier="primary"
            BlueprintIdentifier="TARGET_APP"
            BuildableName="MyApp.app"
            BlueprintName="MyApp"
            ReferencedContainer="container:MyApp.xcodeproj"/>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration="Profiling"/>
   <AnalyzeAction buildConfiguration="Analysis"/>
   <ArchiveAction buildConfiguration="AppStore" revealArchiveInOrganizer="YES"/>
</Scheme>
''';

      final scheme = XcschemeReader.parseXml(
        xml,
        name: 'MyApp',
        path: '/repo/MyApp.xcodeproj/xcshareddata/xcschemes/MyApp.xcscheme',
        containerPath: '/repo/MyApp.xcodeproj',
      );

      expect(scheme.name, 'MyApp');
      expect(scheme.buildAction.buildImplicitDependencies, isFalse);
      expect(scheme.buildAction.parallelizeBuildables, isTrue);
      expect(scheme.buildAction.entries, hasLength(3));
      expect(
        scheme.buildForRunningEntries.map(
          (entry) => entry.buildableReference?.blueprintName,
        ),
        ['Core', 'MyApp'],
      );
      expect(
        scheme.buildAction.entries.first.buildableReference
            ?.resolveContainerProjectPath('/repo', p.posix),
        '/repo/Packages/Core.xcodeproj',
      );
      expect(scheme.runnableTargetName, 'MyApp');
      expect(scheme.launchAction?.runnableBlueprintId, 'TARGET_APP');
      expect(scheme.launchConfiguration, 'Staging');
      expect(scheme.archiveConfiguration, 'AppStore');
      expect(scheme.testBuildConfiguration, 'Testing');
      expect(scheme.profileBuildConfiguration, 'Profiling');
      expect(scheme.analyzeBuildConfiguration, 'Analysis');
      expect(scheme.configurationFor(release: false), 'Staging');
      expect(scheme.configurationFor(release: true), 'AppStore');
    });

    test(
      'never hardcodes Debug or Release when configurations are omitted',
      () {
        const xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<Scheme version="1.7">
   <BuildAction/>
   <LaunchAction/>
   <ArchiveAction/>
</Scheme>
''';

        final scheme = XcschemeReader.parseXml(xml, name: 'Minimal');
        expect(scheme.launchConfiguration, isNull);
        expect(scheme.archiveConfiguration, isNull);
        expect(scheme.configurationFor(release: false), isNull);
        expect(scheme.configurationFor(release: true), isNull);
        expect(scheme.runnableTargetName, isNull);
        expect(scheme.buildAction.buildImplicitDependencies, isTrue);
      },
    );

    test(
      'discovers shared and user schemes while ignoring xcschememanagement',
      () {
        final tmp = Directory.systemTemp.createTempSync('xcscheme_reader_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final proj = Directory(p.join(tmp.path, 'App.xcodeproj'))..createSync();
        final sharedDir = Directory(
          p.join(proj.path, 'xcshareddata', 'xcschemes'),
        )..createSync(recursive: true);
        final userDir = Directory(
          p.join(proj.path, 'xcuserdata', 'alice.xcuserdatad', 'xcschemes'),
        )..createSync(recursive: true);

        File(p.join(sharedDir.path, 'App.xcscheme')).writeAsStringSync('''
<Scheme version="1.7">
  <LaunchAction buildConfiguration="DevShared"/>
  <ArchiveAction buildConfiguration="ProdShared"/>
</Scheme>
''');
        File(
          p.join(sharedDir.path, 'xcschememanagement.plist'),
        ).writeAsStringSync('<plist/>');
        File(p.join(userDir.path, 'App.xcscheme')).writeAsStringSync('''
<Scheme version="1.7">
  <LaunchAction buildConfiguration="DevUser"/>
</Scheme>
''');
        File(p.join(userDir.path, 'Widget.xcscheme')).writeAsStringSync('''
<Scheme version="1.7">
  <LaunchAction buildConfiguration="WidgetDev"/>
  <ArchiveAction buildConfiguration="WidgetRel"/>
</Scheme>
''');

        final reader = XcschemeReader(const NativeTestFileSystem(), p.context);
        final schemes = reader.readSchemesInContainer(proj.path);

        expect(schemes.map((s) => (s.name, s.isShared)), [
          ('App', true),
          ('Widget', false),
        ]);
        expect(schemes.first.launchConfiguration, 'DevShared');
        expect(schemes.last.launchConfiguration, 'WidgetDev');
        expect(
          () => reader.readFile(p.join(sharedDir.path, 'Missing.xcscheme')),
          throwsA(isA<XcrossError>()),
        );
      },
    );

    test('throws FormatException on invalid XML or non-Scheme root', () {
      expect(
        () => XcschemeReader.parseXml('<Scheme', name: 'Broken'),
        throwsFormatException,
      );
      expect(
        () => XcschemeReader.parseXml('<Workspace/>', name: 'WrongRoot'),
        throwsFormatException,
      );
    });
  });
}
