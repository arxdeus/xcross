// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@TestOn('!windows')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/entitlements/entitlements_resolver.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';

import '../support/native_test_file_system.dart';

String _pbxproj(String? entitlements) =>
    '''
// !\$*UTF8*\$!
{
	objects = {
		AA01 = {
			isa = PBXNativeTarget;
			buildConfigurationList = BB01;
			name = iosApp;
			productType = "com.apple.product-type.application";
		};
		BB01 = {
			isa = XCConfigurationList;
			buildConfigurations = (CC01);
		};
		CC01 = {
			isa = XCBuildConfiguration;
			name = Debug;
			buildSettings = {
				${entitlements == null ? '' : 'CODE_SIGN_ENTITLEMENTS = "$entitlements";'}
			};
		};
	};
	rootObject = DD01;
}
''';

const _doctype =
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
    '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n';

String _plist(String key, String value) =>
    '$_doctype<plist version="1.0">\n<dict><key>$key</key>\n'
    '<string>$value</string></dict></plist>\n';

void main() {
  late Directory root;
  late List<String> warnings;
  late EntitlementsResolver resolver;

  setUp(() {
    root = Directory.systemTemp.createTempSync('entitlements-resolver');
    warnings = [];
    resolver = EntitlementsResolver(
      const NativeTestFileSystem(),
      warn: warnings.add,
    );
  });
  tearDown(() => root.deleteSync(recursive: true));

  String write(String relative, String contents) {
    final file = File(p.join(root.path, relative))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(contents);
    return file.path;
  }

  PbxProject project(String? entitlements) => PbxProject.parse(
    _pbxproj(entitlements),
    projectDirectory: p.join(root.path, 'iosApp'),
  );

  test('CODE_SIGN_ENTITLEMENTS wins over a heuristic match', () {
    write('iosApp/iosApp/Example.entitlements', _plist('k', 'heuristic'));
    final declared = write(
      'iosApp/Config/Release.entitlements',
      _plist('k', 'declared'),
    );
    final xcode = project(r'Config/$(NAME).entitlements');
    final resolved = resolver.resolve(
      project: xcode,
      target: xcode.applicationTarget,
      expand: (value) => expandSettingReferences(value, {'NAME': 'Release'}),
      root: root.path,
      appName: 'Example',
    );
    expect(resolved?.path, declared);
    expect(resolved?.origin, EntitlementsOrigin.buildSetting);
    expect(resolved?.entitlements, {'k': 'declared'});
  });

  test('an unresolved variable warns and does not fall back', () {
    write('iosApp/iosApp/Example.entitlements', _plist('k', 'heuristic'));
    final xcode = project(r'$(MISSING).entitlements');
    final resolved = resolver.resolve(
      project: xcode,
      target: xcode.applicationTarget,
      expand: (value) => expandSettingReferences(value, const {}),
      root: root.path,
      appName: 'Example',
    );
    expect(resolved, isNull);
    expect(warnings.single, contains('unknown build setting'));
  });

  test('falls back to the search without the setting', () {
    final found = write('iosApp/iosApp/App.entitlements', _plist('k', 'v'));
    final xcode = project(null);
    final resolved = resolver.resolve(
      project: xcode,
      target: xcode.applicationTarget,
      root: root.path,
      appName: 'Example',
    );
    expect(resolved?.path, found);
    expect(resolved?.origin, EntitlementsOrigin.search);
    expect(resolved?.entitlements, {'k': 'v'});
  });

  test('falls back to the search without a project', () {
    final found = write('nested/deep/App.entitlements', _plist('k', 'v'));
    write('build/Copy.entitlements', _plist('k', 'build'));
    expect(resolver.resolve(root: root.path, appName: 'Example')?.path, found);
  });

  test('prefers the file named after the app', () {
    write('a/One.entitlements', _plist('k', '1'));
    final wanted = write('b/Example.entitlements', _plist('k', '2'));
    expect(resolver.search(root.path, 'example'), wanted);
  });

  test('ambiguous candidates resolve to nothing', () {
    write('a/One.entitlements', _plist('k', '1'));
    write('b/Two.entitlements', _plist('k', '2'));
    expect(resolver.search(root.path, 'Example'), isNull);
  });

  test('a missing declared file warns', () {
    final xcode = project('Missing.entitlements');
    expect(
      resolver.resolve(project: xcode, target: xcode.applicationTarget),
      isNull,
    );
    expect(warnings.single, contains('could not be read'));
  });

  test('a malformed file warns', () {
    final path = write('Bad.entitlements', '<plist><dict><key>');
    expect(resolver.read(path), isNull);
    expect(warnings.single, contains('not a valid plist'));
  });

  test('a non-dictionary file warns', () {
    final path = write(
      'List.entitlements',
      '$_doctype<plist version="1.0"><array/></plist>',
    );
    expect(resolver.read(path), isNull);
    expect(warnings.single, contains('not a dictionary'));
  });

  test('expandSettingReferences leaves unknown references', () {
    expect(
      expandSettingReferences(r'$(A)-${B}-$(C)', {'A': 'x', 'B': 'y'}),
      r'x-y-$(C)',
    );
  });
}
