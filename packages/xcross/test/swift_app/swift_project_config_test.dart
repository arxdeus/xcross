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
import 'package:xcross/src/shared/config/project_settings.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_config.dart';

void main() {
  test('parses minimal swift: section with defaults', () {
    final config = SwiftProjectConfig.parse('swift: {}\n');
    expect(config.orgId, isNull);
    expect(config.bundleId, isNull);
    expect(config.product, isNull);
    expect(config.project, isNull);
    expect(config.scheme, isNull);
    expect(config.infoPath, isNull);
    expect(config.entitlementsPath, isNull);
    expect(config.iconPath, isNull);
    expect(config.resources, isEmpty);
    expect(config.skipLsp, isFalse);
    expect(config.extensions, isEmpty);
  });

  test(
    'parses full swift: section including extensions and ignores sibling keys',
    () {
      const yaml = '''
bundle_id: original
ios_app_dir: iosApp
swift:
  org_id: com.acme
  bundle_id: com.acme.CustomApp
  product: MyApp
  project: Nested/App.xcodeproj
  scheme: AppScheme
  info_path: Support/Info.plist
  entitlements_path: Support/App.entitlements
  icon_path: Resources/AppIcon.png
  resources:
    - Resources/GoogleService-Info.plist
    - Resources/Fonts
  skip_lsp: true
  extensions:
    - product: MyWidget
      info_path: Support/Widget-Info.plist
      resources:
        - Resources/Widget.txt
      entitlements_path: Support/Widget.entitlements
    - product: ShareExt
      bundle_id: com.acme.CustomShare
      info_path: Support/Share-Info.plist
''';

      final config = SwiftProjectConfig.parse(yaml);
      expect(config.orgId, 'com.acme');
      expect(config.bundleId, 'com.acme.CustomApp');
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
      expect(config.skipLsp, isTrue);
      expect(config.extensions, hasLength(2));

      final widget = config.extensions[0];
      expect(widget.product, 'MyWidget');
      expect(widget.bundleId, isNull);
      expect(widget.infoPath, 'Support/Widget-Info.plist');
      expect(widget.resources, ['Resources/Widget.txt']);
      expect(widget.entitlementsPath, 'Support/Widget.entitlements');
      expect(
        widget.resolveBundleId('com.acme.CustomApp'),
        'com.acme.CustomApp.MyWidget',
      );

      final share = config.extensions[1];
      expect(share.product, 'ShareExt');
      expect(share.bundleId, 'com.acme.CustomShare');
      expect(share.infoPath, 'Support/Share-Info.plist');
      expect(share.resources, isEmpty);
      expect(share.entitlementsPath, isNull);
      expect(
        share.resolveBundleId('com.acme.CustomApp'),
        'com.acme.CustomShare',
      );
    },
  );

  group('tryParse and parse section handling', () {
    test('tryParse returns null when YAML is empty or omits swift:', () {
      expect(SwiftProjectConfig.tryParse(''), isNull);
      expect(SwiftProjectConfig.tryParse('# comment only\n'), isNull);
      expect(SwiftProjectConfig.tryParse('bundle_id: original\n'), isNull);
      expect(SwiftProjectConfig.tryParse('ios_app_dir: app/iosApp\n'), isNull);
      expect(SwiftProjectConfig.tryParse('swift:\n'), isNull);
    });

    test('parse throws when swift: section is missing or not a mapping', () {
      expect(
        () => SwiftProjectConfig.parse('bundle_id: original\n'),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('missing "swift" section'),
          ),
        ),
      );
      expect(
        () => SwiftProjectConfig.tryParse('swift: true\n'),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('"swift" must be a YAML mapping'),
          ),
        ),
      );
    });
  });

  group('resolveBundleId', () {
    test('prefers explicit bundle_id over org_id', () {
      final config = SwiftProjectConfig.parse('''
swift:
  org_id: com.example
  bundle_id: org.override.App
''');
      expect(config.resolveBundleId('MyApp'), 'org.override.App');
    });

    test('falls back to <org_id>.<productName>', () {
      final config = SwiftProjectConfig.parse('''
swift:
  org_id: com.example
''');
      expect(config.resolveBundleId('MyApp'), 'com.example.MyApp');
    });

    test('throws XcrossError when neither bundle_id nor org_id is set', () {
      final config = SwiftProjectConfig.parse('swift: {}\n');
      expect(config.tryResolveBundleId('MyApp'), isNull);
      expect(
        () => config.resolveBundleId('MyApp'),
        throwsA(isA<XcrossError>()),
      );
    });
  });

  group('validation errors', () {
    test('rejects invalid YAML and non-map roots', () {
      expect(
        () => SwiftProjectConfig.parse('swift: [\n'),
        throwsA(isA<XcrossError>()),
      );
      expect(
        () => SwiftProjectConfig.parse('- item\n'),
        throwsA(isA<XcrossError>()),
      );
      expect(() => SwiftProjectConfig.parse(''), throwsA(isA<XcrossError>()));
    });

    test('rejects unknown keys with helpful hint or warns when non-strict', () {
      expect(
        () => SwiftProjectConfig.parse('''
swift:
  bundleId: com.example.App
'''),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            allOf(contains('unknown key "bundleId"'), contains('"bundle_id"')),
          ),
        ),
      );

      final warnings = <String>[];
      final nonStrict = SwiftProjectConfig.parse(
        'swift:\n  extra_key: hello\n',
        strictUnknownKeys: false,
        warn: warnings.add,
      );
      expect(nonStrict.product, isNull);
      expect(warnings, hasLength(1));
      expect(warnings.single, contains('unknown key "extra_key"'));
    });

    test('rejects invalid field types and empty strings', () {
      expect(
        () => SwiftProjectConfig.parse('swift:\n  skip_lsp: "yes"\n'),
        throwsA(isA<XcrossError>()),
      );
      expect(
        () => SwiftProjectConfig.parse('swift:\n  resources: foo.txt\n'),
        throwsA(isA<XcrossError>()),
      );
      expect(
        () => SwiftProjectConfig.parse('swift:\n  resources:\n    - 123\n'),
        throwsA(isA<XcrossError>()),
      );
      expect(
        () => SwiftProjectConfig.parse('swift:\n  product: ""\n'),
        throwsA(isA<XcrossError>()),
      );
      expect(
        () => SwiftProjectConfig.parse('swift:\n  123: bad\n'),
        throwsA(isA<XcrossError>()),
      );
    });

    test('requires icon_path to end in .png', () {
      expect(
        () => SwiftProjectConfig.parse(
          'swift:\n  icon_path: Resources/Icon.jpg\n',
        ),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('must end in .png'),
          ),
        ),
      );
      expect(
        () => SwiftProjectConfig.parse('swift:\n  icon_path: Icon.icns\n'),
        throwsA(isA<XcrossError>()),
      );
      expect(
        SwiftProjectConfig.parse('swift:\n  icon_path: Icon.PNG\n').iconPath,
        'Icon.PNG',
      );
    });

    test('validates extension required fields and duplicate products', () {
      expect(
        () => SwiftProjectConfig.parse('''
swift:
  extensions:
    - info_path: Ext/Info.plist
'''),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('swift.extensions[0].product'),
          ),
        ),
      );

      expect(
        () => SwiftProjectConfig.parse('''
swift:
  extensions:
    - product: Widget
'''),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('swift.extensions[0].info_path'),
          ),
        ),
      );

      expect(
        () => SwiftProjectConfig.parse('''
swift:
  extensions:
    - product: Widget
      info_path: A.plist
    - product: Widget
      info_path: B.plist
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
            () => SwiftProjectConfig.parse('swift:\n  icon_path: "$badPath"\n'),
            throwsA(isA<XcrossError>()),
            reason: 'icon_path: $badPath',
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
            () => SwiftProjectConfig.parse('swift:\n  info_path: "$badPath"\n'),
            throwsA(isA<XcrossError>()),
            reason: 'info_path: $badPath',
          );
          expect(
            () => SwiftProjectConfig.parse(
              'swift:\n  entitlements_path: "$badPath"\n',
            ),
            throwsA(isA<XcrossError>()),
            reason: 'entitlements_path: $badPath',
          );
          expect(
            () => SwiftProjectConfig.parse(
              'swift:\n  resources:\n    - "$badPath"\n',
            ),
            throwsA(isA<XcrossError>()),
            reason: 'resources: $badPath',
          );
          expect(
            () => SwiftProjectConfig.parse('''
swift:
  extensions:
    - product: Widget
      info_path: "$badPath"
'''),
            throwsA(isA<XcrossError>()),
            reason: 'swift.extensions[0].info_path: $badPath',
          );
          expect(
            () => SwiftProjectConfig.parse('''
swift:
  extensions:
    - product: Widget
      info_path: Ext/Info.plist
      entitlements_path: "$badPath"
'''),
            throwsA(isA<XcrossError>()),
            reason: 'swift.extensions[0].entitlements_path: $badPath',
          );
          expect(
            () => SwiftProjectConfig.parse('''
swift:
  extensions:
    - product: Widget
      info_path: Ext/Info.plist
      resources:
        - "$badPath"
'''),
            throwsA(isA<XcrossError>()),
            reason: 'swift.extensions[0].resources: $badPath',
          );
        }

        for (final badProject in [
          '/abs/Shared/App.xcodeproj',
          r'C:\Shared\App.xcodeproj',
          '../Shared/App.xcodeproj',
          'Sub/../../Shared/App.xcodeproj',
        ]) {
          expect(
            () =>
                SwiftProjectConfig.parse('swift:\n  project: "$badProject"\n'),
            throwsA(isA<XcrossError>()),
            reason: 'project: $badProject',
          );
        }

        // Normalized internal paths that stay inside projectRoot are allowed.
        final normalized = SwiftProjectConfig.parse('''
swift:
  project: Sub/../App.xcodeproj
  info_path: Support/../Resources/Info.plist
  icon_path: Assets/../Icons/AppIcon.png
  entitlements_path: Support/../App.entitlements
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
            () =>
                SwiftProjectConfig.parse('swift:\n  product: "$badProduct"\n'),
            throwsA(isA<XcrossError>()),
            reason: 'product: $badProduct',
          );
          expect(
            () => SwiftProjectConfig.parse('''
swift:
  extensions:
    - product: "$badProduct"
      info_path: Ext/Info.plist
'''),
            throwsA(isA<XcrossError>()),
            reason: 'swift.extensions[0].product: $badProduct',
          );
        }
      },
    );
  });

  group('SwiftProjectConfigReader and ProjectSettings coexistence', () {
    late Directory root;
    late SwiftProjectConfigReader reader;
    late ProjectSettings settings;

    setUp(() {
      root = Directory.systemTemp.createTempSync('swift-project-config-test-');
      final host = detectPlatformHost();
      reader = SwiftProjectConfigReader(host.fileSystem, host.paths.context);
      settings = ProjectSettings(
        fileSystem: host.fileSystem,
        projectRoot: root.path,
      );
    });

    tearDown(() => root.deleteSync(recursive: true));

    test('returns null and false when xcross_project.yaml lacks swift:', () {
      expect(reader.hasSwiftSection(root.path), isFalse);
      expect(reader.loadIfExists(root.path), isNull);
      expect(() => reader.load(root.path), throwsA(isA<XcrossError>()));

      // Non-swift xcross_project.yaml (e.g. Flutter/Compose) is ignored.
      File(
        p.join(root.path, 'xcross_project.yaml'),
      ).writeAsStringSync('bundle_id: original\n');
      expect(reader.hasSwiftSection(root.path), isFalse);
      expect(reader.loadIfExists(root.path), isNull);
      expect(settings.read('bundle_id'), 'original');
    });

    test(
      'coexists with ProjectSettings bundle_id writes in xcross_project.yaml',
      () async {
        File(p.join(root.path, 'xcross_project.yaml')).writeAsStringSync('''
swift:
  org_id: dev.xcross
  product: Demo
''');
        expect(reader.hasSwiftSection(root.path), isTrue);

        await settings.write('bundle_id', 'prefixed');
        expect(settings.read('bundle_id'), 'prefixed');

        final config = reader.loadIfExists(root.path);
        expect(config, isNotNull);
        expect(config!.orgId, 'dev.xcross');
        expect(config.product, 'Demo');
        expect(config.resolveBundleId(config.product!), 'dev.xcross.Demo');
      },
    );
  });
}
