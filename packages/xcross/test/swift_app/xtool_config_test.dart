// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:cli_kit/composition/native_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/project/xtool_config.dart';

void main() {
  test('parses minimal xtool.yml v1 with defaults', () {
    final config = XtoolConfig.parse('version: 1\n');
    expect(config.version, 1);
    expect(config.orgID, isNull);
    expect(config.bundleID, isNull);
    expect(config.product, isNull);
    expect(config.project, isNull);
    expect(config.scheme, isNull);
    expect(config.infoPath, isNull);
    expect(config.entitlementsPath, isNull);
    expect(config.iconPath, isNull);
    expect(config.resources, isEmpty);
    expect(config.skipLSP, isFalse);
    expect(config.extensions, isEmpty);
  });

  test('parses full xtool.yml v1 schema including extensions', () {
    const yaml = '''
version: 1
orgID: com.acme
bundleID: com.acme.CustomApp
product: MyApp
project: Nested/App.xcodeproj
scheme: AppScheme
infoPath: Support/Info.plist
entitlementsPath: Support/App.entitlements
iconPath: Resources/AppIcon.png
resources:
  - Resources/GoogleService-Info.plist
  - Resources/Fonts
skipLSP: true
extensions:
  - product: MyWidget
    infoPath: Support/Widget-Info.plist
    resources:
      - Resources/Widget.txt
    entitlementsPath: Support/Widget.entitlements
  - product: ShareExt
    bundleID: com.acme.CustomShare
    infoPath: Support/Share-Info.plist
''';

    final config = XtoolConfig.parse(yaml);
    expect(config.version, 1);
    expect(config.orgID, 'com.acme');
    expect(config.bundleID, 'com.acme.CustomApp');
    expect(config.product, 'MyApp');
    expect(config.project, 'Nested/App.xcodeproj');
    expect(config.scheme, 'AppScheme');
    expect(config.infoPath, 'Support/Info.plist');
    expect(config.entitlementsPath, 'Support/App.entitlements');
    expect(config.iconPath, 'Resources/AppIcon.png');
    expect(config.resources, [
      'Resources/GoogleService-Info.plist',
      'Resources/Fonts',
    ]);
    expect(config.skipLSP, isTrue);
    expect(config.extensions, hasLength(2));

    final widget = config.extensions[0];
    expect(widget.product, 'MyWidget');
    expect(widget.bundleID, isNull);
    expect(widget.infoPath, 'Support/Widget-Info.plist');
    expect(widget.resources, ['Resources/Widget.txt']);
    expect(widget.entitlementsPath, 'Support/Widget.entitlements');
    expect(
      widget.resolveBundleId('com.acme.CustomApp'),
      'com.acme.CustomApp.MyWidget',
    );

    final share = config.extensions[1];
    expect(share.product, 'ShareExt');
    expect(share.bundleID, 'com.acme.CustomShare');
    expect(share.infoPath, 'Support/Share-Info.plist');
    expect(share.resources, isEmpty);
    expect(share.entitlementsPath, isNull);
    expect(share.resolveBundleId('com.acme.CustomApp'), 'com.acme.CustomShare');
  });

  group('resolveBundleId', () {
    test('prefers explicit bundleID over orgID', () {
      final config = XtoolConfig.parse('''
version: 1
orgID: com.example
bundleID: org.override.App
''');
      expect(config.resolveBundleId('MyApp'), 'org.override.App');
    });

    test('falls back to <orgID>.<productName>', () {
      final config = XtoolConfig.parse('''
version: 1
orgID: com.example
''');
      expect(config.resolveBundleId('MyApp'), 'com.example.MyApp');
    });

    test('throws XcrossError when neither bundleID nor orgID is set', () {
      final config = XtoolConfig.parse('version: 1\n');
      expect(config.tryResolveBundleId('MyApp'), isNull);
      expect(
        () => config.resolveBundleId('MyApp'),
        throwsA(isA<XcrossError>()),
      );
    });
  });

  group('validation errors', () {
    test('rejects missing, non-integer, or unsupported version', () {
      expect(
        () => XtoolConfig.parse('orgID: com.example\n'),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('missing required "version"'),
          ),
        ),
      );
      expect(
        () => XtoolConfig.parse('version: "1"\n'),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('"version" must be an integer'),
          ),
        ),
      );
      expect(
        () => XtoolConfig.parse('version: 2\n'),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('unsupported version 2'),
          ),
        ),
      );
    });

    test('rejects invalid YAML and non-map roots', () {
      expect(
        () => XtoolConfig.parse('version: [\n'),
        throwsA(isA<XcrossError>()),
      );
      expect(() => XtoolConfig.parse('- item\n'), throwsA(isA<XcrossError>()));
      expect(() => XtoolConfig.parse(''), throwsA(isA<XcrossError>()));
    });

    test('rejects unknown keys with helpful hint or warns when non-strict', () {
      expect(
        () => XtoolConfig.parse('version: 1\nbundleId: com.example.App\n'),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            allOf(contains('unknown key "bundleId"'), contains('"bundleID"')),
          ),
        ),
      );

      final warnings = <String>[];
      final nonStrict = XtoolConfig.parse(
        'version: 1\nextraKey: hello\n',
        strictUnknownKeys: false,
        warn: warnings.add,
      );
      expect(nonStrict.version, 1);
      expect(warnings, hasLength(1));
      expect(warnings.single, contains('unknown key "extraKey"'));
    });

    test('rejects invalid field types and empty strings', () {
      expect(
        () => XtoolConfig.parse('version: 1\nskipLSP: "yes"\n'),
        throwsA(isA<XcrossError>()),
      );
      expect(
        () => XtoolConfig.parse('version: 1\nresources: foo.txt\n'),
        throwsA(isA<XcrossError>()),
      );
      expect(
        () => XtoolConfig.parse('version: 1\nresources:\n  - 123\n'),
        throwsA(isA<XcrossError>()),
      );
      expect(
        () => XtoolConfig.parse('version: 1\nproduct: ""\n'),
        throwsA(isA<XcrossError>()),
      );
      expect(
        () => XtoolConfig.parse('version: 1\n123: bad\n'),
        throwsA(isA<XcrossError>()),
      );
    });

    test('requires iconPath to end in .png', () {
      expect(
        () => XtoolConfig.parse('version: 1\niconPath: Resources/Icon.jpg\n'),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('must end in .png'),
          ),
        ),
      );
      expect(
        () => XtoolConfig.parse('version: 1\niconPath: Icon.icns\n'),
        throwsA(isA<XcrossError>()),
      );
      expect(
        XtoolConfig.parse('version: 1\niconPath: Icon.PNG\n').iconPath,
        'Icon.PNG',
      );
    });

    test('validates extension required fields and duplicate products', () {
      expect(
        () => XtoolConfig.parse('''
version: 1
extensions:
  - infoPath: Ext/Info.plist
'''),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('extensions[0].product'),
          ),
        ),
      );

      expect(
        () => XtoolConfig.parse('''
version: 1
extensions:
  - product: Widget
'''),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('extensions[0].infoPath'),
          ),
        ),
      );

      expect(
        () => XtoolConfig.parse('''
version: 1
extensions:
  - product: Widget
    infoPath: A.plist
  - product: Widget
    infoPath: B.plist
'''),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('duplicate extension product'),
          ),
        ),
      );
    });

    test(
      'rejects absolute paths and .. escapes leaving projectRoot for all path fields',
      () {
        for (final badPath in [
          '/etc/passwd.png',
          r'\Windows\System32\icon.png',
          r'\\server\share\icon.png',
          'C:/secret/icon.png',
          r'C:\secret\icon.png',
          '../escape.png',
          'Assets/../../escape.png',
          r'Assets\..\..\escape.png',
          '.',
        ]) {
          expect(
            () => XtoolConfig.parse('version: 1\niconPath: "$badPath"\n'),
            throwsA(isA<XcrossError>()),
            reason: 'iconPath: $badPath',
          );
        }

        for (final badPath in [
          '/abs/secret.plist',
          r'C:\abs\secret.plist',
          '../secret.plist',
          'Support/../../secret.plist',
          '.',
        ]) {
          expect(
            () => XtoolConfig.parse('version: 1\ninfoPath: "$badPath"\n'),
            throwsA(isA<XcrossError>()),
            reason: 'infoPath: $badPath',
          );
          expect(
            () =>
                XtoolConfig.parse('version: 1\nentitlementsPath: "$badPath"\n'),
            throwsA(isA<XcrossError>()),
            reason: 'entitlementsPath: $badPath',
          );
          expect(
            () => XtoolConfig.parse('version: 1\nresources:\n  - "$badPath"\n'),
            throwsA(isA<XcrossError>()),
            reason: 'resources: $badPath',
          );
          expect(
            () => XtoolConfig.parse('''
version: 1
extensions:
  - product: Widget
    infoPath: "$badPath"
'''),
            throwsA(isA<XcrossError>()),
            reason: 'extensions[0].infoPath: $badPath',
          );
          expect(
            () => XtoolConfig.parse('''
version: 1
extensions:
  - product: Widget
    infoPath: Ext/Info.plist
    entitlementsPath: "$badPath"
'''),
            throwsA(isA<XcrossError>()),
            reason: 'extensions[0].entitlementsPath: $badPath',
          );
          expect(
            () => XtoolConfig.parse('''
version: 1
extensions:
  - product: Widget
    infoPath: Ext/Info.plist
    resources:
      - "$badPath"
'''),
            throwsA(isA<XcrossError>()),
            reason: 'extensions[0].resources: $badPath',
          );
        }

        for (final badProject in [
          '/abs/Shared/App.xcodeproj',
          r'C:\Shared\App.xcodeproj',
          '../Shared/App.xcodeproj',
          'Sub/../../Shared/App.xcodeproj',
        ]) {
          expect(
            () => XtoolConfig.parse('version: 1\nproject: "$badProject"\n'),
            throwsA(isA<XcrossError>()),
            reason: 'project: $badProject',
          );
        }

        // Normalized internal paths that stay inside projectRoot are allowed.
        final normalized = XtoolConfig.parse('''
version: 1
project: Sub/../App.xcodeproj
infoPath: Support/../Resources/Info.plist
iconPath: Assets/../Icons/AppIcon.png
entitlementsPath: Support/../App.entitlements
resources:
  - Assets/Sub/../Fonts
''');
        expect(normalized.project, 'Sub/../App.xcodeproj');
        expect(normalized.infoPath, 'Support/../Resources/Info.plist');
      },
    );

    test(
      'rejects unsafe path characters in product and extensions[*].product',
      () {
        for (final badProduct in [
          '../evil',
          'dir/Widget',
          r'dir\Widget',
          '..',
          '.',
          'C:Widget',
          '   ',
        ]) {
          expect(
            () => XtoolConfig.parse('version: 1\nproduct: "$badProduct"\n'),
            throwsA(isA<XcrossError>()),
            reason: 'product: $badProduct',
          );
          expect(
            () => XtoolConfig.parse('''
version: 1
extensions:
  - product: "$badProduct"
    infoPath: Ext/Info.plist
'''),
            throwsA(isA<XcrossError>()),
            reason: 'extensions[0].product: $badProduct',
          );
        }
      },
    );
  });

  group('XtoolConfigReader', () {
    late Directory root;
    late XtoolConfigReader reader;

    setUp(() {
      root = Directory.systemTemp.createTempSync('xtool-config-test-');
      final host = detectPlatformHost();
      reader = XtoolConfigReader(host.fileSystem, host.paths.context);
    });

    tearDown(() => root.deleteSync(recursive: true));

    test('returns null from loadIfExists when xtool.yml is absent', () {
      expect(reader.exists(root.path), isFalse);
      expect(reader.loadIfExists(root.path), isNull);
      expect(() => reader.load(root.path), throwsA(isA<XcrossError>()));
    });

    test('reads xtool.yml via HostFileSystemInterface when present', () {
      File(
        p.join(root.path, 'xtool.yml'),
      ).writeAsStringSync('version: 1\norgID: dev.xcross\nproduct: Demo\n');
      expect(reader.exists(root.path), isTrue);
      final config = reader.loadIfExists(root.path);
      expect(config, isNotNull);
      expect(config!.resolveBundleId(config.product!), 'dev.xcross.Demo');
    });
  });
}
