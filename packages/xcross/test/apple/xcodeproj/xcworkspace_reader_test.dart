// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/xcodeproj/xcworkspace_reader.dart';
import 'package:xcross/src/shared/errors/errors.dart';

import '../support/native_test_file_system.dart';

void main() {
  group('XcworkspaceReader', () {
    test(
      'resolves group, container, self, absolute, and nested Group refs',
      () {
        const xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<Workspace version="1.0">
   <FileRef location="group:App/App.xcodeproj"/>
   <Group location="container:Packages" name="Packages">
      <FileRef location="group:Core/Core.xcodeproj"/>
      <FileRef location="container:Shared/SharedKit.xcodeproj"/>
      <Group location="group:" name="Virtual">
         <FileRef location="group:UI/UIKitWrapper.xcodeproj"/>
      </Group>
      <FileRef location="group:LocalPkg"/>
   </Group>
   <FileRef location="self:Embedded/Embedded.xcodeproj"/>
   <FileRef location="absolute:/opt/vendor/Vendor.xcodeproj"/>
   <FileRef location="group:App/App.xcodeproj"/>
</Workspace>
''';

        final data = XcworkspaceReader.parseXml(
          xml,
          workspacePath: '/repo/MyWorkspace.xcworkspace',
          paths: p.posix,
        );

        expect(data.workspacePath, '/repo/MyWorkspace.xcworkspace');
        expect(data.hasUnsupportedItems, isFalse);
        expect(data.xcodeprojPaths, [
          '/repo/App/App.xcodeproj',
          '/repo/Packages/Core/Core.xcodeproj',
          '/repo/Shared/SharedKit.xcodeproj',
          '/repo/Packages/UI/UIKitWrapper.xcodeproj',
          '/repo/MyWorkspace.xcworkspace/Embedded/Embedded.xcodeproj',
          '/opt/vendor/Vendor.xcodeproj',
        ]);
        expect(
          data.fileReferences
              .where((ref) => !ref.isXcodeProject)
              .map((ref) => ref.resolvedPath),
          ['/repo/Packages/LocalPkg'],
        );
      },
    );

    test('resolves self: inside an embedded project.xcworkspace', () {
      const xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<Workspace version="1.0">
   <FileRef location="self:"/>
   <FileRef location="group:Pods/Pods.xcodeproj"/>
</Workspace>
''';

      final data = XcworkspaceReader.parseXml(
        xml,
        workspacePath: '/repo/Runner.xcodeproj/project.xcworkspace',
        paths: p.posix,
      );

      expect(data.xcodeprojPaths, [
        '/repo/Runner.xcodeproj',
        '/repo/Pods/Pods.xcodeproj',
      ]);
      expect(data.hasUnsupportedItems, isFalse);
    });

    test('resolves forward-slash XML paths cleanly on Windows contexts', () {
      const xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<Workspace version="1.0">
   <Group location="container:Sub/Dir" name="Dir">
      <FileRef location="group:Nested/App.xcodeproj"/>
      <FileRef location="container:Other.xcodeproj"/>
   </Group>
</Workspace>
''';

      final data = XcworkspaceReader.parseXml(
        xml,
        workspacePath: r'C:\work\App.xcworkspace',
        paths: p.windows,
      );

      expect(data.xcodeprojPaths, [
        r'C:\work\Sub\Dir\Nested\App.xcodeproj',
        r'C:\work\Other.xcodeproj',
      ]);
    });

    test('detects and reports workspace-level unsupported items cleanly', () {
      const xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<Workspace version="1.0">
   <FileRef location="group:App.xcodeproj"/>
   <FileSystemSynchronizedRootGroup path="Sources"/>
   <fileSystemSynchronizedGroup location="group:Shared"/>
   <FileRef location="developer:Platforms/iPhoneOS.platform"/>
   <FileRef location="unknown:foo"/>
   <FileRef/>
</Workspace>
''';

      final data = XcworkspaceReader.parseXml(
        xml,
        workspacePath: '/repo/App.xcworkspace',
        paths: p.posix,
      );

      expect(data.xcodeprojPaths, ['/repo/App.xcodeproj']);
      expect(data.hasUnsupportedItems, isTrue);
      expect(data.unsupportedItems.map((item) => item.kind), [
        'FileSystemSynchronizedRootGroup',
        'fileSystemSynchronizedGroup',
        'developerLocation',
        'unsupportedLocation',
        'missingLocation',
      ]);
    });

    test(
      'reads contents.xcworkspacedata from disk via HostFileSystemInterface',
      () {
        final tmp = Directory.systemTemp.createTempSync('xcworkspace_reader_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final wsDir = Directory(p.join(tmp.path, 'Demo.xcworkspace'))
          ..createSync();
        File(p.join(wsDir.path, 'contents.xcworkspacedata')).writeAsStringSync(
          '''
<?xml version="1.0" encoding="UTF-8"?>
<Workspace version="1.0">
   <FileRef location="group:App/Demo.xcodeproj"/>
</Workspace>
''',
        );

        final reader = XcworkspaceReader(
          const NativeTestFileSystem(),
          p.context,
        );
        final data = reader.read(wsDir.path);
        expect(data.xcodeprojPaths, [
          p.normalize(p.join(tmp.path, 'App', 'Demo.xcodeproj')),
        ]);
        expect(reader.tryRead(p.join(tmp.path, 'Missing.xcworkspace')), isNull);
        expect(
          () => reader.read(p.join(tmp.path, 'Missing.xcworkspace')),
          throwsA(isA<XcrossError>()),
        );
      },
    );

    test('throws FormatException on malformed XML or wrong root element', () {
      expect(
        () => XcworkspaceReader.parseXml(
          '<Workspace>',
          workspacePath: '/repo/App.xcworkspace',
          paths: p.posix,
        ),
        throwsFormatException,
      );
      expect(
        () => XcworkspaceReader.parseXml(
          '<Scheme version="1.7"/>',
          workspacePath: '/repo/App.xcworkspace',
          paths: p.posix,
        ),
        throwsFormatException,
      );
    });

    test('deduplicates seenProjects case-insensitively on Windows while '
        'preserving POSIX case sensitivity', () {
      const xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<Workspace version="1.0">
   <FileRef location="group:App/App.xcodeproj"/>
   <FileRef location="group:app/app.XCODEPROJ"/>
</Workspace>
''';

      final winData = XcworkspaceReader.parseXml(
        xml,
        workspacePath: r'C:\work\App.xcworkspace',
        paths: p.windows,
      );
      expect(winData.xcodeprojPaths, [r'C:\work\App\App.xcodeproj']);

      final posixData = XcworkspaceReader.parseXml(
        xml,
        workspacePath: '/work/App.xcworkspace',
        paths: p.posix,
      );
      expect(posixData.xcodeprojPaths, [
        '/work/App/App.xcodeproj',
        '/work/app/app.XCODEPROJ',
      ]);
    });
  });
}
