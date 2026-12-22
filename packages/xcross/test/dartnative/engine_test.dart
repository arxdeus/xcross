// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/dartnative/dartnative_engine.dart';
import 'package:xcross/src/shared/dartnative/dartnative_project_resolver.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';

import 'runtime_fixture.dart';

void main() {
  test('stages only the selected folded slice with its original names', () async {
    final temp = Directory.systemTemp.createTempSync('dn engine ');
    addTearDown(() => temp.deleteSync(recursive: true));
    final sdk = p.join(temp.path, 'SDK');
    final runtime = dnRuntime(temp.path);
    final engine = dartNativeEngine(runtime, sdk, FlutterBuildMode.release);
    File write(String path, [String data = 'pin']) => File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(data);
    write(p.join(sdk, 'bin', 'internal', 'engine.version'));
    for (final stamp in ['ios-sdk', 'flutter_sdk']) {
      write(p.join(sdk, 'bin', 'cache', '$stamp.stamp'));
    }
    write(engine.vmSnapshotData);
    write(engine.isolateSnapshotData);
    write(p.join(engine.patchedSdkRoot, 'platform_strong.dill'));
    final source = p.join(engine.engineDirectory, 'flutter.xcframework');
    const framework = 'ios-arm64/Flutter.framework';
    final files = {
      'Info.plist': 'outer',
      '$framework/Flutter': 'binary',
      '$framework/Info.plist': PropertyListSerialization.stringWithPropertyList(
        {'MinimumOSVersion': '16.2', 'FlutterEngine': 'upstream-revision'},
      ),
      '$framework/PrivacyInfo.xcprivacy': 'privacy',
      '$framework/icudtl.dat': 'data',
      '$framework/Headers/Flutter.h': '#import "FlutterExample.h"',
      '$framework/Headers/FlutterExample.h': 'header',
      '$framework/Modules/module.modulemap': 'module',
      'ios-arm64/dSYMs/Flutter.framework.dSYM/Contents/Resources/DWARF/Flutter':
          'symbols',
    };
    for (final file in files.entries) {
      write(p.join(source, file.key.toLowerCase()), file.value);
    }
    write(p.join(source, 'ios-arm64_x86_64-simulator', 'unrelated'));

    Future<String> prepare() =>
        prepareDartNativeEngine(runtime, engine, temp.path);
    final staged = await prepare();
    expect(p.isWithin(p.join(temp.path, 'build'), staged), isTrue);
    expect(
      runtime.policy.selectEngineSlice(staged),
      p.join(staged, 'ios-arm64'),
    );
    expect(engine.engineMinimumOsVersion, '16.2');
    // File.exists alone would also pass for the wrong spelling on Windows.
    Map<String, String> contents(String root) => {
      for (final file in Directory(
        root,
      ).listSync(recursive: true).whereType<File>())
        p.split(p.relative(file.path, from: root)).join('/'): file
            .readAsStringSync(),
    };
    expect(contents(staged), files);
    expect(contents(source), {
      for (final file in files.entries) file.key.toLowerCase(): file.value,
      'ios-arm64_x86_64-simulator/unrelated': 'pin',
    });

    final stale = write(p.join(staged, 'stale'));
    expect(await prepare(), staged);
    expect(stale.existsSync(), isFalse);
    File(
      p.join(source, 'ios-arm64', 'flutter.framework', 'info.plist'),
    ).deleteSync();
    await expectLater(prepare(), throwsA(isA<FlutterBuildError>()));
  });
}
