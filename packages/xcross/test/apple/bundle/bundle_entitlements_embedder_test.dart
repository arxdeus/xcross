// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/bundle/bundle_entitlements_embedder.dart';
import 'package:xcross/src/shared/apple/mach_o_code_signature.dart';
import 'package:xcross/src/shared/artifact/app_capabilities.dart';
import 'package:xcross/src/shared/artifact/app_entitlements.dart';
import 'package:xcross/src/shared/artifact/embedded_extension.dart';

import '../../host_operations_fixtures.dart';
import '../support/linkable_macho_fixture.dart';
import '../support/native_test_file_system.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('xcross-entitlements-embedder-');
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  String plistXml(Map<String, Object> entries) =>
      PropertyListSerialization.stringWithPropertyList(entries);

  test(
    'expandEntitlementValue expands variables and drops unresolved team values',
    () {
      final expanded = BundleEntitlementsEmbedder.expandEntitlementValue(
        {
          'application-identifier':
              r'$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)',
          'com.apple.security.application-groups': [
            'group.com.example.shared',
            r'${TeamIdentifierPrefix}private',
          ],
          'empty-after-drop': [r'$(AppIdentifierPrefix)only'],
          'preserved-empty': <Object?>[],
          'aps-environment': 'development',
          'raw-data': ByteData.sublistView(Uint8List.fromList([1, 2, 3])),
        },
        const {'PRODUCT_BUNDLE_IDENTIFIER': 'com.example.app'},
      );

      expect(expanded, {
        'com.apple.security.application-groups': ['group.com.example.shared'],
        'preserved-empty': <Object?>[],
        'aps-environment': 'development',
        'raw-data': Uint8List.fromList([1, 2, 3]),
      });
    },
  );

  test(
    'resolve synthesizes metadata when includePlistMetadata is true and omits when false',
    () {
      final entitlementsPath = p.join(root.path, 'App.entitlements');
      File(entitlementsPath).writeAsStringSync(
        plistXml({
          'aps-environment': 'production',
          'com.apple.security.application-groups': [r'group.$(PRODUCT_NAME)'],
          'com.apple.developer.associated-domains': ['applinks:example.com'],
        }),
      );

      final embedder = BundleEntitlementsEmbedder(
        fileSystem: const NativeTestFileSystem(),
        paths: p.context,
        log: fixtureLog(),
      );

      final withMeta = embedder.resolve(
        projectRoot: root.path,
        appName: 'Demo',
        explicitEntitlementsPath: entitlementsPath,
        variables: const {'PRODUCT_NAME': 'demo'},
      );
      expect(withMeta.entitlements['aps-environment'], 'production');
      expect(withMeta.appGroups, ['group.demo']);
      expect(
        withMeta.plistMetadata[AppCapabilities.infoPlistKey],
        containsAll(['PUSH_NOTIFICATIONS', 'APP_GROUPS', 'ASSOCIATED_DOMAINS']),
      );
      expect(
        withMeta.plistMetadata[AppEntitlements.infoPlistKey],
        withMeta.entitlements,
      );
      expect(
        withMeta.plistMetadata[AppExtensionEntitlements.appGroupsInfoKey],
        ['group.demo'],
      );

      final withoutMeta = embedder.resolve(
        projectRoot: root.path,
        appName: 'Demo',
        explicitEntitlementsPath: entitlementsPath,
        variables: const {'PRODUCT_NAME': 'demo'},
        includePlistMetadata: false,
      );
      expect(withoutMeta.plistMetadata, isEmpty);
      expect(withoutMeta.appGroups, ['group.demo']);
    },
  );

  test(
    'embedMap signs nested appex before host app and skips non-Mach-O binaries',
    () async {
      final appDir = p.join(root.path, 'Demo.app');
      final extDir = p.join(appDir, 'PlugIns', 'Share.appex');
      final nonMachODir = p.join(appDir, 'PlugIns', 'Dummy.appex');
      Directory(extDir).createSync(recursive: true);
      Directory(nonMachODir).createSync(recursive: true);

      File(p.join(appDir, 'Info.plist')).writeAsStringSync(
        plistXml({
          'CFBundleExecutable': 'Demo',
          'CFBundleIdentifier': 'com.example.demo',
        }),
      );
      File(p.join(appDir, 'Demo')).writeAsBytesSync(linkableMachO());

      File(p.join(extDir, 'Info.plist')).writeAsStringSync(
        plistXml({
          'CFBundleExecutable': 'Share',
          'CFBundleIdentifier': 'com.example.demo.share',
        }),
      );
      File(p.join(extDir, 'Share')).writeAsBytesSync(linkableMachO());

      File(p.join(nonMachODir, 'Info.plist')).writeAsStringSync(
        plistXml({
          'CFBundleExecutable': 'Dummy',
          'CFBundleIdentifier': 'com.example.demo.dummy',
        }),
      );
      File(p.join(nonMachODir, 'Dummy')).writeAsStringSync('not-a-macho');

      final warnings = <String>[];
      final embedder = BundleEntitlementsEmbedder(
        fileSystem: const NativeTestFileSystem(),
        paths: p.context,
        log: fixtureLog(),
        warn: warnings.add,
      );

      final signed = await embedder.embedMap({
        appDir: {'aps-environment': 'development'},
        extDir: {
          'com.apple.security.application-groups': ['group.com.example.shared'],
        },
        nonMachODir: {'aps-environment': 'development'},
      }, appPath: appDir);

      expect(signed, [p.join(extDir, 'Share'), p.join(appDir, 'Demo')]);
      expect(warnings, isEmpty);

      expect(
        MachOCodeSignature.embeddedEntitlementsXml(
          File(p.join(appDir, 'Demo')).readAsBytesSync(),
        ),
        contains('aps-environment'),
      );
      expect(
        MachOCodeSignature.embeddedEntitlementsXml(
          File(p.join(extDir, 'Share')).readAsBytesSync(),
        ),
        contains('group.com.example.shared'),
      );
    },
  );
}
