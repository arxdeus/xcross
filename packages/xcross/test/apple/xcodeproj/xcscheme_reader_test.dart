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

    test(
      'resolves empty "container:" subpath to schemeContainer when it names an '
      '.xcodeproj',
      () {
        const ref = XcschemeBuildableReference(
          referencedContainer: 'container:',
        );
        expect(
          ref.resolveContainerProjectPath(
            '/repo',
            p.posix,
            schemeContainer: '/repo/MyApp.xcodeproj',
          ),
          '/repo/MyApp.xcodeproj',
        );
        expect(
          ref.resolveContainerProjectPath('/repo/MyApp.xcodeproj', p.posix),
          '/repo/MyApp.xcodeproj',
        );
        expect(
          ref.resolveContainerProjectPath(
            '/repo',
            p.posix,
            schemeContainer: '/repo/MyWorkspace.xcworkspace',
          ),
          isNull,
        );
        expect(ref.resolveContainerProjectPath('/repo', p.posix), isNull);
      },
    );

    test('discoverSchemes deduplicates containers and workspace-vs-project schemes '
        'while keeping unrelated project schemes of the same name', () {
      final tmp = Directory.systemTemp.createTempSync('xcscheme_dedup_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final wsDir = Directory(p.join(tmp.path, 'App.xcworkspace'))
        ..createSync();
      final appProj = Directory(p.join(tmp.path, 'App.xcodeproj'))
        ..createSync();
      final otherProj = Directory(p.join(tmp.path, 'Other.xcodeproj'))
        ..createSync();

      final wsSchemes = Directory(
        p.join(wsDir.path, 'xcshareddata', 'xcschemes'),
      )..createSync(recursive: true);
      final appSchemes = Directory(
        p.join(appProj.path, 'xcshareddata', 'xcschemes'),
      )..createSync(recursive: true);
      final otherSchemes = Directory(
        p.join(otherProj.path, 'xcshareddata', 'xcschemes'),
      )..createSync(recursive: true);

      File(p.join(wsSchemes.path, 'App.xcscheme')).writeAsStringSync('''
<Scheme version="1.7">
  <BuildAction>
    <BuildActionEntries>
      <BuildActionEntry buildForRunning="YES">
        <BuildableReference BlueprintName="App" ReferencedContainer="container:App.xcodeproj"/>
      </BuildActionEntry>
    </BuildActionEntries>
  </BuildAction>
  <ArchiveAction buildConfiguration="WorkspaceRelease"/>
</Scheme>
''');
      File(p.join(appSchemes.path, 'App.xcscheme')).writeAsStringSync('''
<Scheme version="1.7">
  <BuildAction>
    <BuildActionEntries>
      <BuildActionEntry buildForRunning="YES">
        <BuildableReference BlueprintName="App" ReferencedContainer="container:"/>
      </BuildActionEntry>
    </BuildActionEntries>
  </BuildAction>
  <ArchiveAction buildConfiguration="ProjectRelease"/>
</Scheme>
''');
      File(p.join(appSchemes.path, 'LocalOnly.xcscheme')).writeAsStringSync('''
<Scheme version="1.7">
  <ArchiveAction buildConfiguration="LocalRelease"/>
</Scheme>
''');
      // Unrelated project defining a scheme with the same name as the workspace scheme.
      File(p.join(otherSchemes.path, 'App.xcscheme')).writeAsStringSync('''
<Scheme version="1.7">
  <BuildAction>
    <BuildActionEntries>
      <BuildActionEntry buildForRunning="YES">
        <BuildableReference BlueprintName="OtherApp" ReferencedContainer="container:"/>
      </BuildActionEntry>
    </BuildActionEntries>
  </BuildAction>
  <ArchiveAction buildConfiguration="OtherRelease"/>
</Scheme>
''');

      final reader = XcschemeReader(const NativeTestFileSystem(), p.context);

      // Duplicate container path is collapsed, and workspace "App" beats App.xcodeproj "App".
      final fromWsFirst = reader.discoverSchemes([
        wsDir.path,
        appProj.path,
        appProj.path,
      ]);
      expect(fromWsFirst.map((s) => (s.name, s.archiveConfiguration)), [
        ('App', 'WorkspaceRelease'),
        ('LocalOnly', 'LocalRelease'),
      ]);
      expect(fromWsFirst.first.containerPath, p.normalize(wsDir.path));

      // Even when project precedes workspace in containerPaths, workspace wins.
      final fromProjFirst = reader.discoverSchemes([appProj.path, wsDir.path]);
      expect(fromProjFirst.map((s) => (s.name, s.archiveConfiguration)), [
        ('LocalOnly', 'LocalRelease'),
        ('App', 'WorkspaceRelease'),
      ]);

      // Same-named scheme in Other.xcodeproj (referencing a different container) is kept.
      final withOther = reader.discoverSchemes([
        wsDir.path,
        appProj.path,
        otherProj.path,
      ]);
      expect(withOther.map((s) => (s.name, s.archiveConfiguration)), [
        ('App', 'WorkspaceRelease'),
        ('LocalOnly', 'LocalRelease'),
        ('App', 'OtherRelease'),
      ]);
    });
  });
}
