// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/dartnative/dartnative_engine.dart';
import 'package:xcross/src/shared/dartnative/dartnative_project_resolver.dart';
import 'package:xcross/src/shared/flutter/build/ios_engine_cache.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';

import 'runtime_fixture.dart';

void main() {
  late String root;
  late FlutterBuildRuntime<LinuxHost> runtime;
  late IosEngineCache<LinuxHost> engine;

  setUp(() {
    final temp = Directory.systemTemp.createTempSync('dn engine ');
    addTearDown(() => temp.deleteSync(recursive: true));
    root = temp.path;
    final sdk = p.join(root, 'SDK');
    runtime = dnRuntime(root);
    engine = dartNativeEngine(runtime, sdk, FlutterBuildMode.release);
    _write(p.join(sdk, 'bin', 'internal', 'engine.version'));
    _write(p.join(sdk, 'bin', 'cache', 'ios-sdk.stamp'));
    _write(p.join(sdk, 'bin', 'cache', 'flutter_sdk.stamp'));
    _write(engine.vmSnapshotData);
    _write(engine.isolateSnapshotData);
    _write(p.join(engine.patchedSdkRoot, 'platform_strong.dill'));
  });

  const framework = 'ios-arm64/Flutter.framework';
  final deviceFiles = {
    'Info.plist': 'outer',
    '$framework/Flutter': 'binary',
    '$framework/Info.plist': PropertyListSerialization.stringWithPropertyList({
      'MinimumOSVersion': '16.2',
      'FlutterEngine': 'upstream-revision',
    }),
    '$framework/PrivacyInfo.xcprivacy': 'privacy',
    '$framework/icudtl.dat': 'data',
    '$framework/Headers/Flutter.h': '#import "FlutterExample.h"',
    '$framework/Headers/FlutterExample.h': 'header',
    '$framework/Modules/module.modulemap': 'module',
    'ios-arm64/dSYMs/Flutter.framework.dSYM/Contents/Resources/DWARF/Flutter':
        'symbols',
  };
  final lowercaseFiles = {
    for (final file in deviceFiles.entries) file.key.toLowerCase(): file.value,
    'ios-arm64_x86_64-simulator/unrelated': 'pin',
  };

  String precache({bool lowercase = false}) {
    final name = lowercase ? 'flutter.xcframework' : 'Flutter.xcframework';
    final source = p.join(engine.engineDirectory, name);
    final files = lowercase ? lowercaseFiles : deviceFiles;
    for (final file in files.entries) {
      _write(p.normalize(p.join(source, file.key)), file.value);
    }
    return source;
  }

  Future<String> prepare() => prepareDartNativeEngine(runtime, engine, root);

  test('uses a correctly cased SDK directly without staging', () async {
    final source = precache();
    expect(await prepare(), source);
    expect(Directory(p.join(root, 'build')).existsSync(), isFalse);
  });

  test('reads the minimum OS version from the lowercase SDK plist', () {
    precache(lowercase: true);
    expect(engine.engineMinimumOsVersion, '16.2');
  });

  test('restores exact casing for just the selected device slice', () async {
    final source = precache(lowercase: true);
    final staged = await prepare();
    final build = p.join(root, 'build');
    expect(
      p.isWithin(build, staged),
      isTrue,
      reason: 'Expected $staged under $build',
    );
    expect(p.basename(staged), 'Flutter.xcframework');
    expect(
      runtime.policy.selectEngineSlice(staged),
      p.join(staged, 'ios-arm64'),
    );
    expect(_contents(staged), deviceFiles);
    expect(_contents(source), lowercaseFiles, reason: 'SDK must not change');
  });

  test('preparing again removes stale files from the staged copy', () async {
    precache(lowercase: true);
    final staged = await prepare();
    _write(p.join(staged, 'stale'));
    expect(await prepare(), staged);
    expect(_contents(staged), deviceFiles);
  });

  test('a staged copy cannot mask a missing SDK Info.plist', () async {
    final source = precache(lowercase: true);
    await prepare();
    final frameworkDir = p.join(source, 'ios-arm64', 'flutter.framework');
    File(p.join(frameworkDir, 'info.plist')).deleteSync();
    await expectLater(prepare(), throwsA(isA<FlutterBuildError>()));
  });
}

void _write(String path, [String data = 'pin']) {
  File(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(data);
}

// List the actual names: File.exists also accepts the wrong case on Windows.
Map<String, String> _contents(String root) {
  final entries = Directory(root).listSync(recursive: true);
  final files = <String, String>{};
  for (final file in entries.whereType<File>()) {
    final relative = p.relative(file.path, from: root);
    files[p.split(relative).join('/')] = file.readAsStringSync();
  }
  return files;
}
