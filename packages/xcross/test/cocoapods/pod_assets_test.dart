// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/cocoapods/pod_assets.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';

import '../support/test_file_system.dart';

void main() {
  late Directory root;
  const base = 'Pods/Target Support Files/Pods-Sample/Pods-Sample-resources';
  const inputs = '$base-Debug-input-files.xcfilelist';
  void put(String path, [String contents = '']) {
    File(p.joinAll([root.path, ...path.split('/')]))
      ..createSync(recursive: true)
      ..writeAsStringSync(contents);
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('pod assets ');
  });
  tearDown(() => root.deleteSync(recursive: true));
  ({List<SwiftPmResourceBundle> bundles, List<SwiftPmBundleResource> resources})
  collect() => podAssets(
    fileSystem: const IoFileSystem(longPathPrefix: true),
    directory: root.path,
    appTarget: 'Sample',
    configuration: 'Debug',
    minimumOs: '15.0',
  );
  test(
    'file list selects generated bundle, localized and opaque resources',
    () {
      put(inputs, r'''
${PODS_ROOT}/Target Support Files/Pods-Sample/Pods-Sample-resources.sh
${PODS_ROOT}/../LocalKit/en.lproj/Kit.strings
${PODS_ROOT}/Kit/Media.bundle
${PODS_CONFIGURATION_BUILD_DIR}/LocalKit/KitPrivacy.bundle''');
      put('$base-Release-input-files.xcfilelist', 'bad');
      put('LocalKit/en.lproj/Kit.strings');
      put('Pods/Kit/Media.bundle/icon.png');
      put('LocalKit/PrivacyInfo.xcprivacy');
      put('Pods/Pods.xcodeproj/project.pbxproj', '''
{objects = {
 T = {isa = PBXNativeTarget; name = "LocalKit-KitPrivacy"; productType = "com.apple.product-type.bundle"; productReference = P; buildPhases = (R,);};
 P = {isa = PBXFileReference; path = KitPrivacy.bundle; sourceTree = BUILT_PRODUCTS_DIR;};
 R = {isa = PBXResourcesBuildPhase; files = (B,);};
 B = {isa = PBXBuildFile; fileRef = F;};
 G = {isa = PBXGroup; children = (F,); path = ../LocalKit; sourceTree = "<group>";};
 F = {isa = PBXFileReference; path = PrivacyInfo.xcprivacy; sourceTree = "<group>";};
 };}''');
      final result = collect();
      expect(result.resources.map((r) => r.relative), [
        p.join('en.lproj', 'Kit.strings'),
        'Media.bundle',
      ]);
      final bundle = result.bundles.single;
      expect(p.basename(bundle.bundlePath), 'KitPrivacy.bundle');
      expect(bundle.minimumOsVersion, '15.0');
      expect(
        bundle.resources!.single.source,
        p.join(root.path, 'LocalKit', 'PrivacyInfo.xcprivacy'),
      );
    },
  );
  test(
    'use_frameworks! collects only active framework assets despite stale static list',
    () {
      put(inputs, r'${PODS_ROOT}/stale.txt');
      put('Pods/stale.txt');
      put('Pods/other.txt');
      put('Pods/Kit/logo.png');
      put('Pods/Kit/PrivacyInfo.xcprivacy');
      put('Pods/Pods.xcodeproj/project.pbxproj', '''
{objects = {
 A = {isa = PBXNativeTarget; name = "Pods-Sample"; productType = "com.apple.product-type.framework"; dependencies = (D,);};
 D = {isa = PBXTargetDependency; target = K;};
 K = {isa = PBXNativeTarget; name = Kit; productType = "com.apple.product-type.framework"; dependencies = (E,); buildPhases = (R,);};
 R = {isa = PBXResourcesBuildPhase; files = (L,B,);};
 L = {isa = PBXBuildFile; fileRef = Logo;};
 Logo = {isa = PBXFileReference; path = Kit/logo.png; sourceTree = SOURCE_ROOT;};
 B = {isa = PBXBuildFile; fileRef = P;};
 P = {isa = PBXFileReference; path = KitPrivacy.bundle; sourceTree = BUILT_PRODUCTS_DIR;};
 E = {isa = PBXTargetDependency; target = T;};
 T = {isa = PBXNativeTarget; name = "Kit-KitPrivacy"; productType = "com.apple.product-type.bundle"; productReference = P; buildPhases = (Privacy,);};
 Privacy = {isa = PBXResourcesBuildPhase; files = (M,);};
 M = {isa = PBXBuildFile; fileRef = Manifest;};
 Manifest = {isa = PBXFileReference; path = Kit/PrivacyInfo.xcprivacy; sourceTree = SOURCE_ROOT;};
 U = {isa = PBXNativeTarget; name = Other; productType = "com.apple.product-type.framework"; buildPhases = (OtherResources,);};
 OtherResources = {isa = PBXResourcesBuildPhase; files = (O,);};
 O = {isa = PBXBuildFile; fileRef = OtherFile;};
 OtherFile = {isa = PBXFileReference; path = other.txt; sourceTree = SOURCE_ROOT;};
 };}''');
      final result = collect();
      expect(
        result.resources.single.source,
        p.join(root.path, 'Pods', 'Kit', 'logo.png'),
      );
      final bundle = result.bundles.single;
      expect(bundle.targetName, 'Kit');
      expect(p.basename(bundle.bundlePath), 'KitPrivacy.bundle');
      expect(
        bundle.resources!.single.source,
        p.join(root.path, 'Pods', 'Kit', 'PrivacyInfo.xcprivacy'),
      );
    },
  );
  test('allows only external development roots recorded by pod install', () {
    final external = Directory.systemTemp.createTempSync('development pod ');
    addTearDown(() => external.deleteSync(recursive: true));
    final path = p.join(external.path, 'sample.txt');
    File(path).writeAsStringSync('development');
    final relative = p.relative(path, from: p.join(root.path, 'Pods'));
    put(inputs, r'${PODS_ROOT}/' + p.split(relative).join('/'));
    expect(collect, throwsA(isA<XcrossError>()));
    put('Pods/Manifest.lock', '''
EXTERNAL SOURCES:
  Sample:
    :path: '${external.path.replaceAll(r'\', '/')}'
''');
    expect(collect().resources.single.relative, 'sample.txt');
  });
  test('matches a development root by directory identity, not spelling', () {
    final ext = Directory.systemTemp.createTempSync('pod sources ');
    addTearDown(() => ext.deleteSync(recursive: true));
    final pod = Directory(p.join(ext.path, 'LocalKit'))..createSync();
    final alias = Link(p.join(ext.path, 'alias'))..createSync(pod.path);
    final file = File(p.join(pod.path, 'nested', 'notice.txt'))
      ..createSync(recursive: true);
    final relative = p.relative(file.path, from: p.join(root.path, 'Pods'));
    put(inputs, r'${PODS_ROOT}/' + p.split(relative).join('/'));
    put(
      'Pods/Manifest.lock',
      "EXTERNAL SOURCES:\n  Kit:\n    :path: '${alias.path}'\n",
    );
    expect(collect().resources.single.source, file.path);
    final outside = File(p.join(ext.path, 'outside.txt'))..createSync();
    final escape = p.relative(outside.path, from: p.join(root.path, 'Pods'));
    put(inputs, r'${PODS_ROOT}/' + p.split(escape).join('/'));
    expect(collect, throwsA(isA<XcrossError>()));
  });
  test('script fallback selects configuration without executing shell', () {
    put('LocalKit/sample.txt');
    put('$base.sh', r'''
if [[ "$CONFIGURATION" == "Release" ]]; then
 install_resource "${PODS_ROOT}/missing"
fi
if [[ "$CONFIGURATION" == "Debug" ]]; then
 install_resource "${PODS_ROOT}/../LocalKit/sample.txt"
fi''');
    expect(collect().resources.single.relative, 'sample.txt');
  });
  test('rejects unsafe paths, reserved outputs and portable collisions', () {
    put('Pods/Kit/Info.plist');
    put('Pods/Kit/a.xib');
    put('Pods/Kit/A.nib');
    for (final path in [
      '../../escape',
      r'Kit/..\escape',
      'Kit/Info.plist',
      'Kit/a.xib\n\${PODS_ROOT}/Kit/A.nib',
    ]) {
      put(inputs, '\${PODS_ROOT}/$path');
      expect(collect, throwsA(isA<XcrossError>()), reason: path);
    }
  });
}
