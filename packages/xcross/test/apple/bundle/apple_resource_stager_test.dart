// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/bundle/apple_resource_stager.dart';
import 'package:xcross/src/shared/apple/xcodeproj/ios_bundle_resources.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';

import '../../host_operations_fixtures.dart';
import '../support/native_test_file_system.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('xcross-apple-resource-stager-');
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  String sampleXib() => File(
    p.join(
      'test',
      'apple',
      'interface_builder',
      'fixtures',
      'variant_labels.xib',
    ),
  ).readAsStringSync();

  String sampleXcstrings(String key, String value) => jsonEncode({
    'sourceLanguage': 'en',
    'version': '1.0',
    'strings': {
      key: {
        'localizations': {
          'en': {
            'stringUnit': {'state': 'translated', 'value': value},
          },
          'fr': {
            'stringUnit': {'state': 'translated', 'value': '$value-fr'},
          },
        },
      },
    },
  });

  test(
    'compileAndStage compiles .xcstrings, .xib, and binary .plist resources',
    () async {
      final resDir = p.join(root.path, 'res');
      final bundleDir = p.join(root.path, 'App.app');
      Directory(resDir).createSync(recursive: true);

      final xcstrings = p.join(resDir, 'Localizable.xcstrings');
      File(xcstrings).writeAsStringSync(sampleXcstrings('hello', 'World'));

      final xib = p.join(resDir, 'Overlay.xib');
      File(xib).writeAsStringSync(sampleXib());

      final infoXml = p.join(resDir, 'Custom.plist');
      File(infoXml).writeAsStringSync(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
        '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
        '<plist version="1.0"><dict><key>Flag</key><true/></dict></plist>',
      );

      final warnings = <String>[];
      final stager = AppleResourceStager(
        fileSystem: const NativeTestFileSystem(),
        paths: p.context,
        log: fixtureLog(),
        onWarn: warnings.add,
      );

      final staged = await stager.compileAndStage(
        resourcePaths: [xcstrings, xib, infoXml],
        bundleDir: bundleDir,
        moduleName: 'Demo',
        minimumOsVersion: '16.0',
      );

      expect(warnings, isEmpty);
      expect(staged.copiedCount, greaterThanOrEqualTo(3));
      expect(
        File(p.join(bundleDir, 'en.lproj', 'Localizable.strings')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(bundleDir, 'fr.lproj', 'Localizable.strings')).existsSync(),
        isTrue,
      );
      expect(File(p.join(bundleDir, 'Overlay.nib')).existsSync(), isTrue);
      expect(
        File(p.join(bundleDir, 'Custom.plist')).readAsBytesSync().sublist(0, 8),
        'bplist00'.codeUnits,
      );
    },
  );

  test(
    'IosBundleResources.stage collects .xcstrings and .xib and compileXcodeResources compiles them',
    () async {
      final iosDir = p.join(root.path, 'ios');
      final bundleDir = p.join(root.path, 'App.app');
      final runnerDir = p.join(iosDir, 'Runner');
      final xcodeproj = p.join(iosDir, 'Runner.xcodeproj');
      Directory(runnerDir).createSync(recursive: true);
      Directory(xcodeproj).createSync(recursive: true);

      File(
        p.join(runnerDir, 'Localizable.xcstrings'),
      ).writeAsStringSync(sampleXcstrings('title', 'Title'));
      File(p.join(runnerDir, 'Overlay.xib')).writeAsStringSync(sampleXib());

      File(p.join(xcodeproj, 'project.pbxproj')).writeAsStringSync(r'''
// !$*UTF8*$!
{
  archiveVersion = 1;
  classes = {};
  objectVersion = 54;
  objects = {
    1111 = {isa = PBXFileReference; lastKnownFileType = text.json.xcstrings; path = Localizable.xcstrings; sourceTree = "<group>"; };
    1112 = {isa = PBXFileReference; lastKnownFileType = file.xib; path = Overlay.xib; sourceTree = "<group>"; };
    1113 = {isa = PBXGroup; children = (1111, 1112); path = Runner; sourceTree = "<group>"; };
    1114 = {isa = PBXGroup; children = (1113); sourceTree = "<group>"; };
    2221 = {isa = PBXBuildFile; fileRef = 1111; };
    2222 = {isa = PBXBuildFile; fileRef = 1112; };
    3331 = {isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (2221, 2222); runOnlyForDeploymentPostprocessing = 0; };
    4441 = {isa = XCBuildConfiguration; buildSettings = { PRODUCT_NAME = Runner; }; name = Debug; };
    4442 = {isa = XCConfigurationList; buildConfigurations = (4441); defaultConfigurationName = Debug; };
    5551 = {isa = PBXNativeTarget; buildConfigurationList = 4442; buildPhases = (3331); buildRules = (); dependencies = (); name = Runner; productName = Runner; productType = "com.apple.product-type.application"; };
    6661 = {isa = PBXProject; attributes = {}; buildConfigurationList = 4442; mainGroup = 1114; targets = (5551); };
  };
  rootObject = 6661;
}
''');

      const fs = NativeTestFileSystem();
      final reader = PbxProjectReader(fs, p.context);
      final staged =
          await IosBundleResources(
            fs,
            p.context,
            reader,
            copier: RecursiveDirectoryCopier(fileSystem: fs, paths: p.context),
          ).stage(
            projectRoot: root.path,
            bundleDir: bundleDir,
            iosDirectory: iosDir,
          );

      expect(staged.xcstringsFiles, [
        p.join(runnerDir, 'Localizable.xcstrings'),
      ]);
      expect(staged.xibFiles, [p.join(runnerDir, 'Overlay.xib')]);
      // Raw .xcstrings / .xib were not copied verbatim into the bundle.
      expect(
        File(p.join(bundleDir, 'Localizable.xcstrings')).existsSync(),
        isFalse,
      );
      expect(File(p.join(bundleDir, 'Overlay.xib')).existsSync(), isFalse);

      await AppleResourceStager(
        fileSystem: fs,
        paths: p.context,
        log: fixtureLog(),
      ).compileXcodeResources(
        staged: staged,
        bundleDir: bundleDir,
        infoPlist: const {
          'UIDeviceFamily': [1],
        },
        deploymentTarget: '16.0',
        moduleName: 'Runner',
      );

      expect(
        File(p.join(bundleDir, 'en.lproj', 'Localizable.strings')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(bundleDir, 'fr.lproj', 'Localizable.strings')).existsSync(),
        isTrue,
      );
      expect(File(p.join(bundleDir, 'Overlay.nib')).existsSync(), isTrue);
    },
  );
}
