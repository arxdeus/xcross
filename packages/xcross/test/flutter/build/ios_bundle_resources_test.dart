// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@TestOn('!windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/xcodeproj/ios_bundle_resources.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';

import '../../host_operations_fixtures.dart';
import '../flutter_test_runtime.dart';

void main() {
  late Directory tmp;
  late Directory project;
  late Directory runner;
  late Directory bundle;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('ios_bundle_resources_test-');
    project = Directory(p.join(tmp.path, 'project'))..createSync();
    runner = Directory(p.join(project.path, 'ios', 'Runner'))
      ..createSync(recursive: true);
    bundle = Directory(p.join(tmp.path, 'Runner.app'))..createSync();
  });

  tearDown(() => tmp.delete(recursive: true));

  test('finds a uniquely relocated target resource', () async {
    _file(runner, 'ServiceConfig.plist', 'config');
    _writeProject(project, appRefs: ['SERVICE_CONFIG']);

    await _stage(project, bundle);

    expect(
      _bundleFile(bundle, 'ServiceConfig.plist').readAsStringSync(),
      'config',
    );
  });

  test('copies arbitrary resources only from the application target', () async {
    _file(runner, 'Included.plist', 'included');
    _file(runner, 'NotAMember.plist', 'loose');
    _file(runner, 'Extension.plist', 'extension');
    _file(runner, 'Payload/nested/value.txt', 'nested');
    _file(runner, 'Assets.xcassets/Contents.json', '{}');
    _writeProject(project, appRefs: ['INCLUDED', 'PAYLOAD', 'ASSETS']);

    await _stage(project, bundle);

    expect(
      _bundleFile(bundle, 'Included.plist').readAsStringSync(),
      'included',
    );
    expect(
      _bundleFile(bundle, 'Payload/nested/value.txt').readAsStringSync(),
      'nested',
    );
    expect(_bundleFile(bundle, 'NotAMember.plist').existsSync(), isFalse);
    expect(_bundleFile(bundle, 'Extension.plist').existsSync(), isFalse);
    expect(
      Directory(p.join(bundle.path, 'Assets.xcassets')).existsSync(),
      isFalse,
    );
  });

  test('warns when an application target resource is missing', () async {
    _writeProject(project, appRefs: ['SERVICE_CONFIG']);
    final warnings = <String>[];

    await testIPhoneRuntime().resources.stage(
      projectRoot: project.path,
      bundleDir: bundle.path,
      warn: warnings.add,
    );

    expect(warnings, [
      'Skipping missing bundle resources: ServiceConfig.plist',
    ]);
  });

  test('reads the app icon name from the build configuration', () async {
    _writeProject(project, appRefs: const [], flavorAppIcon: 'AppIcon-prod');

    final debug = await _stage(project, bundle);
    expect(debug.appIconName, 'AppIcon');
    expect(debug.deviceFamily, [1, 2]);
    expect(debug.alternateAppIconNames, ['AppIconRed', 'AppIconBlue']);
    expect(debug.accentColorName, 'AccentColor');
    expect(debug.includeAllAppIcons, isFalse);
    expect(
      (await _stage(
        project,
        bundle,
        configuration: 'Release-prod',
      )).appIconName,
      'AppIcon-prod',
    );
  });

  test(
    'hands asset catalogs and uncompiled storyboards to the compiler',
    () async {
      _file(runner, 'Assets.xcassets/Contents.json', '{}');
      _file(runner, 'Base.lproj/Main.storyboard', 'source');
      _writeProject(project, appRefs: ['ASSETS', 'STORYBOARD']);

      final staged = await _stage(project, bundle);

      expect(staged.assetCatalogs, [p.join(runner.path, 'Assets.xcassets')]);
      expect(staged.storyboards, [
        p.join(runner.path, 'Base.lproj', 'Main.storyboard'),
      ]);
      expect(
        staged.storyboard('Main', p.context),
        p.join(runner.path, 'Base.lproj', 'Main.storyboard'),
      );
      expect(staged.storyboard('LaunchScreen', p.context), isNull);
      expect(Directory(bundle.path).listSync(), isEmpty);
    },
  );

  test('falls back to the Flutter template layout without a project', () async {
    _file(runner, 'Assets.xcassets/Contents.json', '{}');
    _file(runner, 'Base.lproj/LaunchScreen.storyboard', 'source');

    final staged = await _stage(project, bundle);

    expect(staged.assetCatalogs, [p.join(runner.path, 'Assets.xcassets')]);
    expect(
      staged.storyboard('LaunchScreen', p.context),
      p.join(runner.path, 'Base.lproj', 'LaunchScreen.storyboard'),
    );
  });

  test('expands localized variant groups and preserves localization', () async {
    _file(runner, 'Base.lproj/Labels.strings', 'base');
    _file(runner, 'fr.lproj/Labels.strings', 'fr');
    _writeProject(project, appRefs: ['VARIANT']);

    await _stage(project, bundle);

    expect(
      _bundleFile(bundle, 'Base.lproj/Labels.strings').readAsStringSync(),
      'base',
    );
    expect(
      _bundleFile(bundle, 'fr.lproj/Labels.strings').readAsStringSync(),
      'fr',
    );
  });

  test(
    'uses adjacent compiled storyboard and puts Base output at root',
    () async {
      _file(runner, 'Base.lproj/Main.storyboard', 'source');
      _file(runner, 'Base.lproj/Main.storyboardc/scene.nib', 'compiled');
      _writeProject(project, appRefs: ['STORYBOARD']);

      await _stage(project, bundle);

      expect(
        _bundleFile(bundle, 'Main.storyboardc/scene.nib').readAsStringSync(),
        'compiled',
      );
      expect(
        Directory(p.join(bundle.path, 'Base.lproj')).existsSync(),
        isFalse,
      );
    },
  );

  test('discovers a non-Runner Xcode project', () async {
    _file(runner, 'Included.plist', 'included');
    _writeProject(project, appRefs: ['INCLUDED'], projectName: 'Custom');

    await _stage(project, bundle);

    expect(
      _bundleFile(bundle, 'Included.plist').readAsStringSync(),
      'included',
    );
  });

  test('skips malformed Runner for a parseable application project', () {
    _writeProject(project, appRefs: [], projectName: 'Custom');
    final runnerProject = Directory(
      p.join(project.path, 'ios', 'Runner.xcodeproj'),
    )..createSync(recursive: true);
    File(
      p.join(runnerProject.path, 'project.pbxproj'),
    ).writeAsStringSync('{ malformed');

    expect(
      testIPhoneRuntime().projects.findPbxproj(project.path),
      endsWith(p.join('Custom.xcodeproj', 'project.pbxproj')),
    );
  });

  test('prefers an application project over non-app Runner', () {
    _writeProject(
      project,
      appRefs: [],
      productType: 'com.apple.product-type.framework',
    );
    _writeProject(project, appRefs: [], projectName: 'Custom');

    expect(
      testIPhoneRuntime().projects.findPbxproj(project.path),
      endsWith(p.join('Custom.xcodeproj', 'project.pbxproj')),
    );
  });

  test('falls back deterministically when no project has an app target', () {
    _writeProject(
      project,
      appRefs: [],
      projectName: 'Zeta',
      productType: 'com.apple.product-type.framework',
    );
    _writeProject(
      project,
      appRefs: [],
      projectName: 'Alpha',
      productType: 'com.apple.product-type.framework',
    );

    expect(
      testIPhoneRuntime().projects.findPbxproj(project.path),
      endsWith(p.join('Alpha.xcodeproj', 'project.pbxproj')),
    );
  });

  test('stages synchronized application resources conservatively', () async {
    _file(runner, 'Payload/nested/value.txt', 'resource');
    _file(runner, 'Source.swift', 'source');
    _file(runner, 'Info.plist', 'plist');
    _file(runner, 'Settings.plist', 'settings');
    _file(runner, 'Excluded.txt', 'excluded');
    _writeProject(
      project,
      appRefs: [],
      synchronized: true,
      exceptions: ['Excluded.txt'],
    );

    await _stage(project, bundle);

    expect(_bundleFile(bundle, 'value.txt').readAsStringSync(), 'resource');
    expect(_bundleFile(bundle, 'Source.swift').existsSync(), isFalse);
    expect(_bundleFile(bundle, 'Info.plist').existsSync(), isFalse);
    expect(
      _bundleFile(bundle, 'Settings.plist').readAsStringSync(),
      'settings',
    );
    expect(_bundleFile(bundle, 'Excluded.txt').existsSync(), isFalse);
  });

  test('CopyPlistFile sorts the framework keys before encoding', () {
    const key = '<key>CFBundleName</key>\n  <string>App</string>';
    final shuffled = _appFrameworkInfo
        .replaceFirst(key, '')
        .replaceFirst('<dict>', '<dict>$key');
    expect(
      base64.encode(binaryPlistResource(shuffled)),
      _nativeAppFrameworkInfoBinary,
    );
  });

  test(
    'excludes target Info.plist but copies another plist resource',
    () async {
      _file(runner, 'Info.plist', 'info');
      _file(runner, 'Settings.plist', 'settings');
      _file(project, 'ios/Flutter/AppFrameworkInfo.plist', _appFrameworkInfo);
      _writeProject(project, appRefs: ['INFO', 'SETTINGS', 'FRAMEWORK_INFO']);

      await _stage(project, bundle);

      expect(_bundleFile(bundle, 'Info.plist').existsSync(), isFalse);
      // Xcode 26.6 ships it at the app root as a binary plist; these are
      // the native Runner.app/AppFrameworkInfo.plist's bytes.
      expect(
        base64.encode(
          _bundleFile(bundle, 'AppFrameworkInfo.plist').readAsBytesSync(),
        ),
        _nativeAppFrameworkInfoBinary,
      );
      expect(
        _bundleFile(bundle, 'Settings.plist').readAsStringSync(),
        'settings',
      );
    },
  );
  test(
    'resource classification and destinations use selected mapped filesystem',
    () async {
      final fileSystem = FixtureMappedFileSystem(tmp);
      final paths = p.Context(style: p.Style.posix);
      final copier = RecursiveDirectoryCopier(
        fileSystem: fileSystem,
        paths: paths,
      );
      const root = '/selected-resource-project';
      const source = '/selected-resource-input';
      const destination = '/selected-resource-bundle.app';
      fileSystem.file('$source/Settings.plist')
        ..createSync(recursive: true)
        ..writeAsStringSync('selected resource');
      fileSystem.file('$source/Payload/nested/value.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('selected directory');
      fileSystem.file('$root/ios/Runner.xcodeproj/project.pbxproj')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
{
 rootObject = PROJECT;
 objects = {
 PROJECT = { isa = PBXProject; };
 APP = { isa = PBXNativeTarget; productType = com.apple.product-type.application; buildPhases = (RESOURCES); };
 RESOURCES = { isa = PBXResourcesBuildPhase; files = (SETTINGS_BUILD, PAYLOAD_BUILD); };
 SETTINGS_BUILD = { isa = PBXBuildFile; fileRef = SETTINGS; };
 PAYLOAD_BUILD = { isa = PBXBuildFile; fileRef = PAYLOAD; };
 SETTINGS = { isa = PBXFileReference; path = /selected-resource-input/Settings.plist; sourceTree = "<absolute>"; };
 PAYLOAD = { isa = PBXFileReference; path = /selected-resource-input/Payload; sourceTree = "<absolute>"; };
 }
}
''');
      final resources = IosBundleResources(
        fileSystem,
        paths,
        PbxProjectReader(fileSystem, paths),
        copier: copier,
      );
      fileSystem.touched.clear();
      await resources.stage(projectRoot: root, bundleDir: destination);
      expect(
        fileSystem.file('$destination/Settings.plist').readAsStringSync(),
        'selected resource',
      );
      expect(
        fileSystem
            .file('$destination/Payload/nested/value.txt')
            .readAsStringSync(),
        'selected directory',
      );
      expect(fileSystem.touched, contains('$source/Settings.plist'));
      expect(fileSystem.touched, contains('$source/Payload'));
      expect(fileSystem.touched, contains('$destination/Settings.plist'));
      expect(
        fileSystem.touched,
        contains('$destination/Payload/nested/value.txt'),
      );
      expect(File('$destination/Settings.plist').existsSync(), isFalse);
    },
  );

  test(
    'project discovery and synchronized walks return logical mapped paths',
    () async {
      final fileSystem = FixtureMappedFileSystem(tmp);
      final paths = p.Context(style: p.Style.posix);
      const root = '/mapped-project';
      void write(String path, String contents) => fileSystem.file(path)
        ..createSync(recursive: true)
        ..writeAsStringSync(contents);
      write('$root/ios/Runner/Payload/value.txt', 'synchronized');
      write('$root/ios/Runner/Excluded.txt', 'excluded');
      write('$root/ios/Runner/Moved/Relocated.plist', 'relocated');
      write('$root/ios/App.xcodeproj/project.pbxproj', '''
{
 rootObject = PROJECT;
 objects = {
 PROJECT = { isa = PBXProject; };
 APP = { isa = PBXNativeTarget; productType = com.apple.product-type.application; buildPhases = (RESOURCES); fileSystemSynchronizedGroups = (SYNC); };
 RESOURCES = { isa = PBXResourcesBuildPhase; files = (RELOCATED_BUILD); };
 RELOCATED_BUILD = { isa = PBXBuildFile; fileRef = RELOCATED; };
 RELOCATED = { isa = PBXFileReference; path = Runner/Relocated.plist; sourceTree = SOURCE_ROOT; };
 SYNC = { isa = PBXFileSystemSynchronizedRootGroup; path = Runner; sourceTree = SOURCE_ROOT; exceptions = (EXCEPTIONS); };
 EXCEPTIONS = { isa = PBXFileSystemSynchronizedBuildFileExceptionSet; target = APP; membershipExceptions = (Excluded.txt, Moved/Relocated.plist); };
 }
}
''');
      final reader = PbxProjectReader(fileSystem, paths);
      final pbxproj = reader.findPbxproj(root);
      expect(pbxproj, '$root/ios/App.xcodeproj/project.pbxproj');
      final project = reader.parseFile(pbxproj!)!;
      expect(
        project.synchronizedFiles(
          project.applicationTarget!,
          fileSystem: fileSystem,
        ),
        ['$root/ios/Runner/Payload/value.txt'],
      );

      const bundle = '/mapped-bundle.app';
      await IosBundleResources(
        fileSystem,
        paths,
        reader,
        copier: RecursiveDirectoryCopier(fileSystem: fileSystem, paths: paths),
      ).stage(projectRoot: root, bundleDir: bundle);
      expect(
        fileSystem.file('$bundle/value.txt').readAsStringSync(),
        'synchronized',
      );
      expect(
        fileSystem.file('$bundle/Relocated.plist').readAsStringSync(),
        'relocated',
      );
      expect(fileSystem.file('$bundle/Excluded.txt').existsSync(), isFalse);
    },
  );
}

Future<StagedIosResources> _stage(
  Directory project,
  Directory bundle, {
  String configuration = 'Debug',
}) => testIPhoneRuntime().resources.stage(
  projectRoot: project.path,
  bundleDir: bundle.path,
  configuration: configuration,
);

File _bundleFile(Directory bundle, String relative) =>
    File(p.join(bundle.path, relative));

void _file(Directory root, String relative, String contents) {
  final file = File(p.join(root.path, relative));
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(contents);
}

void _writeProject(
  Directory project, {
  required List<String> appRefs,
  String projectName = 'Runner',
  bool synchronized = false,
  List<String> exceptions = const [],
  String productType = 'com.apple.product-type.application',
  String flavorAppIcon = '',
}) {
  final xcodeproj = Directory(
    p.join(project.path, 'ios', '$projectName.xcodeproj'),
  )..createSync(recursive: true);
  const references = {
    'INCLUDED': 'Included.plist',
    'PAYLOAD': 'Payload',
    'ASSETS': 'Assets.xcassets',
    'INFO': 'Info.plist',
    'SETTINGS': 'Settings.plist',
    'FRAMEWORK_INFO': '../Flutter/AppFrameworkInfo.plist',
    'STORYBOARD': 'Base.lproj/Main.storyboard',
    'SERVICE_CONFIG': 'ServiceConfig.plist',
  };
  final objects = StringBuffer(r'''
// !$*UTF8*$!
{
  rootObject = PROJECT;
  objects = {
    PROJECT = { isa = PBXProject; };
    RUNNER_GROUP = { isa = PBXGroup; path = Runner; children = (
      INCLUDED, PAYLOAD, ASSETS, INFO, SETTINGS, STORYBOARD, VARIANT,
    ); };
    FLUTTER_GROUP = { isa = PBXGroup; path = Flutter; children = (FRAMEWORK_INFO); };
''');
  for (final entry in references.entries) {
    objects.writeln(
      '    ${entry.key} = { isa = PBXFileReference; path = ${entry.value}; sourceTree = "<group>"; };',
    );
  }
  objects.write('''
    VARIANT = { isa = PBXVariantGroup; path = Labels.strings; children = (BASE_LABELS, FR_LABELS); };
    BASE_LABELS = { isa = PBXFileReference; path = Base.lproj/Labels.strings; sourceTree = "<group>"; };
    FR_LABELS = { isa = PBXFileReference; path = fr.lproj/Labels.strings; sourceTree = "<group>"; };
    APP_CONFIG_LIST = { isa = XCConfigurationList; buildConfigurations = (APP_CONFIG${flavorAppIcon.isEmpty ? '' : ', PROD_CONFIG'}); };
    APP_CONFIG = { isa = XCBuildConfiguration; name = Debug; buildSettings = { INFOPLIST_FILE = Runner/Info.plist; ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon; TARGETED_DEVICE_FAMILY = "1,2"; ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES = "AppIconRed AppIconBlue"; ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor; }; };
    ${flavorAppIcon.isEmpty ? '' : 'PROD_CONFIG = { isa = XCBuildConfiguration; name = Release-prod; buildSettings = { INFOPLIST_FILE = Runner/Info.plist; ASSETCATALOG_COMPILER_APPICON_NAME = $flavorAppIcon; }; };'}
    APP_TARGET = { isa = PBXNativeTarget; productType = $productType; buildConfigurationList = APP_CONFIG_LIST; buildPhases = (APP_RESOURCES); ${synchronized ? 'fileSystemSynchronizedGroups = (SYNC_GROUP);' : ''} };
    ${synchronized ? 'SYNC_GROUP = { isa = PBXFileSystemSynchronizedRootGroup; path = Runner; sourceTree = SOURCE_ROOT; exceptions = (SYNC_EXCEPTIONS); };\n    SYNC_EXCEPTIONS = { isa = PBXFileSystemSynchronizedBuildFileExceptionSet; target = APP_TARGET; membershipExceptions = (${exceptions.join(', ')}); };' : ''}
    APP_RESOURCES = { isa = PBXResourcesBuildPhase; files = (
''');
  for (final ref in appRefs) {
    objects.writeln('      APP_BUILD_$ref,');
  }
  objects.write('''
    ); };
    EXT_TARGET = { isa = PBXNativeTarget; productType = com.apple.product-type.app-extension; buildPhases = (EXT_RESOURCES); };
    EXT_RESOURCES = { isa = PBXResourcesBuildPhase; files = (EXT_BUILD); };
    EXTENSION = { isa = PBXFileReference; path = Runner/Extension.plist; sourceTree = SOURCE_ROOT; };
    EXT_BUILD = { isa = PBXBuildFile; fileRef = EXTENSION; };
''');
  for (final ref in appRefs) {
    objects.writeln(
      '    APP_BUILD_$ref = { isa = PBXBuildFile; fileRef = $ref; };',
    );
  }
  objects.write('''
  };
}
''');
  File(p.join(xcodeproj.path, 'project.pbxproj')).writeAsStringSync('$objects');
}

/// Flutter 3.47's template ios/Flutter/AppFrameworkInfo.plist.
const _appFrameworkInfo = '''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>App</string>
  <key>CFBundleIdentifier</key>
  <string>io.flutter.flutter.app</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>App</string>
  <key>CFBundlePackageType</key>
  <string>FMWK</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleSignature</key>
  <string>????</string>
  <key>CFBundleVersion</key>
  <string>1.0</string>
</dict>
</plist>
''';

const _nativeAppFrameworkInfoBinary =
    'YnBsaXN0MDDZAQIDBAUGBwgJCgsMDQsODxAPXxAZQ0ZCdW5kbGVEZXZlbG9wbWVudFJlZ2lvbl8QEkNGQnVuZGxlRXhlY3V0YWJsZV8QEkNGQnVuZGxlSWRlbnRpZmllcl8QHUNGQnVuZGxlSW5mb0RpY3Rpb25hcnlWZXJzaW9uXENGQnVuZGxlTmFtZV8QE0NGQnVuZGxlUGFja2FnZVR5cGVfEBpDRkJ1bmRsZVNob3J0VmVyc2lvblN0cmluZ18QEUNGQnVuZGxlU2lnbmF0dXJlXxAPQ0ZCdW5kbGVWZXJzaW9uUmVuU0FwcF8QFmlvLmZsdXR0ZXIuZmx1dHRlci5hcHBTNi4wVEZNV0tTMS4wVD8/Pz8ACAAbADcATABhAIEAjgCkAMEA1QDnAOoA7gEHAQsBEAEUAAAAAAAAAgEAAAAAAAAAEQAAAAAAAAAAAAAAAAAAARk=';
