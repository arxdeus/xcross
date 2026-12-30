// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/cocoapods/pod_binaries.dart';
import 'package:xcross/src/shared/errors/errors.dart';

import '../swift_app/builder/support/swift_builder_fixtures.dart';

void main() {
  late SwiftBuilderFixtureHarness h;
  late String root;
  late PbxProject project;
  File file(String path) {
    final f = File(h.paths.join(root, path));
    f.parent.createSync(recursive: true);
    return f;
  }

  void bundle(String name, {bool archive = false, bool dynamic = false}) {
    final entries = StringBuffer();
    for (final id in ['intel', 'device', 'sim']) {
      final product = archive ? 'lib$name.a' : '$name.framework';
      entries.write('''
<dict>
      <key>LibraryIdentifier</key><string>$id</string>
      <key>LibraryPath</key><string>$product</string>
      <key>SupportedPlatform</key><string>ios</string>
      <key>SupportedArchitectures</key><array><string>${id == 'intel' ? 'x86_64' : 'arm64'}</string></array>
      ${id == 'device' ? '' : '<key>SupportedPlatformVariant</key><string>simulator</string>'}
      ${archive ? '<key>HeadersPath</key><string>Headers</string>' : ''}
      </dict>''');
      final base = '$name.xcframework/$id';
      final binary = file(archive ? '$base/$product' : '$base/$product/$name');
      if (dynamic) {
        final bytes = ByteData(32)
          ..setUint32(0, 0xfeedfacf, Endian.little)
          ..setUint32(12, 6, Endian.little);
        binary.writeAsBytesSync(bytes.buffer.asUint8List());
      } else {
        binary.writeAsStringSync('!<arch>\n');
      }
      if (archive) file('$base/Headers/module.modulemap').createSync();
      if (dynamic) {
        file('$base/$product/Modules/module.modulemap').createSync();
        file('$base/$product/Headers/$name.h').createSync();
      }
    }
    file('$name.xcframework/Info.plist').writeAsStringSync(
      '''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict><key>AvailableLibraries</key><array>$entries</array></dict></plist>''',
    );
  }

  setUp(() {
    h = SwiftBuilderFixtureHarness.create();
    root = h.paths.join(h.rootDir.path, 'Pods');
    project = PbxProject.parse(r'''
{ rootObject = P; objects = {
    P = {isa = PBXProject; targets = (A,B,C);};
    A = {isa = PBXAggregateTarget; name = Pods-App; dependencies = (DB);};
    DB = {isa = PBXTargetDependency; target = B;};
    B = {isa = PBXNativeTarget; name = Selected; buildPhases = (F,S);};
    C = {isa = PBXNativeTarget; name = Other; buildPhases = (OF);};
    OF = {isa = PBXFrameworksBuildPhase; files = (OB);};
    OB = {isa = PBXBuildFile; fileRef = OtherRef;};
    OtherRef = {isa = PBXFileReference; path = libOther.a; sourceTree = SOURCE_ROOT;};
    F = {isa = PBXFrameworksBuildPhase; files = (BF,AB);};
    AB = {isa = PBXBuildFile; fileRef = ArchiveRef;};
    ArchiveRef = {isa = PBXFileReference; path = "Vendor Kit/libDirect.a"; sourceTree = SOURCE_ROOT;};
    BF = {isa = PBXBuildFile; fileRef = Ref;};
    Ref = {isa = PBXFileReference; path = Direct.xcframework; sourceTree = SOURCE_ROOT;};
    S = {isa = PBXShellScriptBuildPhase; name = "[CP] Copy XCFrameworks"; inputPaths = ("${PODS_ROOT}/Static.xcframework"); inputFileListPaths = ("$(PODS_ROOT)/$(CONFIGURATION).xcfilelist");};
    };}''', projectDirectory: root);
    file(
      'Debug.xcfilelist',
    ).writeAsStringSync(r'${PODS_ROOT}/Archive.xcframework');
    for (final name in ['Selected', 'Other']) {
      file(
        'Target Support Files/$name/$name-xcframeworks.sh',
      ).writeAsStringSync(
        'install_xcframework "\${PODS_ROOT}/$name Kit.xcframework" "$name" "framework"\n',
      );
    }
    file('Vendor Kit/libDirect.a').writeAsStringSync('!<arch>\n');
    file('libOther.a').writeAsStringSync('!<arch>\n');
    bundle('Direct');
    bundle('Static');
    bundle('Archive', archive: true);
    bundle('Selected Kit', dynamic: true);
  });
  tearDown(() => h.dispose());
  PodBinaries plan(String id) => podBinaries(
    platform: id == 'sim' ? h.simulatorTarget() : h.iphoneTarget(),
    project: project,
    root: root,
    aggregateId: 'A',
    configuration: 'Debug',
  );
  for (final id in ['device', 'sim']) {
    test(
      'selects only arm64 $id inputs and embeds only dynamic frameworks',
      () {
        final result = plan(id);
        String slice(String name) =>
            h.paths.join(root, '$name.xcframework', id);
        final dynamicPath = h.paths.join(
          slice('Selected Kit'),
          'Selected Kit.framework',
        );
        expect(result.libraries, [
          h.paths.join(root, 'Vendor Kit', 'libDirect.a'),
          h.paths.join(slice('Archive'), 'libArchive.a'),
        ]);
        expect(result.frameworkPaths, [
          slice('Direct'),
          slice('Static'),
          slice('Selected Kit'),
        ]);
        expect(result.linkFlags, [
          '-framework',
          'Direct',
          '-framework',
          'Static',
          '-framework',
          'Selected Kit',
        ]);
        expect(result.embedFrameworks, [dynamicPath]);
        expect(result.headerPaths, [
          h.paths.join(slice('Archive'), 'Headers'),
          h.paths.join(dynamicPath, 'Headers'),
        ]);
        expect(result.moduleMaps, [
          h.paths.join(slice('Archive'), 'Headers', 'module.modulemap'),
          h.paths.join(dynamicPath, 'Modules', 'module.modulemap'),
        ]);
      },
    );
  }
  test('skips a module map clang cannot parse, but links its framework', () {
    const map =
        'Selected Kit.xcframework/device/Selected Kit.framework/Modules/module.modulemap';
    file(map).writeAsStringSync('framework module gRPC-C++ { export * }');
    final result = plan('device');
    expect(result.moduleMaps, hasLength(1));
    expect(result.linkFlags, contains('Selected Kit'));
    expect(result.embedFrameworks, hasLength(1));
  });
  test('missing binary fails before linking', () {
    file('Direct.xcframework/device/Direct.framework/Direct').deleteSync();
    expect(() => plan('device'), throwsA(isA<XcrossError>()));
  });
}
