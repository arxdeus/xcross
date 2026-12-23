// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/flutter/build/ios_engine_cache.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';

/// Return the XCFramework for Pods, the Runner and the app bundle.
/// Windows `dn precache` lowercases filenames that iOS looks up by exact
/// spelling. Restore those names in the build tree, never in the SDK.
@internal
Future<String> prepareDartNativeEngine<T extends PlatformHostInterface>(
  FlutterBuildRuntime<T> runtime,
  IosEngineCache<T> engine,
  String projectRoot,
) async {
  final source = engine.checkSdkArtifacts();
  if (!source.needsStaging) return engine.flutterXcframework;

  final paths = runtime.host.paths.context;
  final fs = runtime.host.fileSystem;
  final slice = paths.dirname(source.framework);
  final umbrella = fs.file(
    paths.join(source.framework, 'headers', 'flutter.h'),
  );
  final names = await _canonicalNames(umbrella);

  final output = runtime.policy.buildDirectory(
    projectRoot,
    'xcross-dartnative-${engine.mode.name}',
  );
  final staged = paths.join(output, 'Flutter.xcframework');
  final directory = fs.directory(staged);
  if (directory.existsSync()) await directory.delete(recursive: true);
  await runtime.directoryCopier.copy(
    slice,
    paths.join(staged, paths.basename(slice)),
    canonicalNames: names,
  );

  // The XCFramework's own plist sits outside the selected slice.
  final xcframework = paths.dirname(slice);
  for (final name in const ['Info.plist', 'info.plist']) {
    final plist = fs.file(paths.join(xcframework, name));
    if (!plist.existsSync()) continue;
    await plist.copy(fs.file(paths.join(staged, 'Info.plist')).path);
    break;
  }
  return staged;
}

// Flutter.h retains the original spelling of its imports. Only accept header
// basenames from the SDK, never paths.
Future<List<String>> _canonicalNames(File umbrella) async {
  if (!umbrella.existsSync()) return _engineNames;
  final contents = await umbrella.readAsString();
  final headerImport = RegExp(r'#import\s+"(Flutter\w+\.h)"');
  return [
    ..._engineNames,
    for (final match in headerImport.allMatches(contents)) match[1]!,
  ];
}

// Mixed-case names not recoverable from imports, as shipped in DartNative
// 1.16.0's ios-release.zip under Flutter.xcframework/ios-arm64/.
const _engineNames = [
  'Flutter.framework',
  'Flutter',
  'Info.plist',
  'PrivacyInfo.xcprivacy',
  'Modules',
  'Headers',
  'Flutter.h',
  'FlutterHourFormat.h', // Not imported by Flutter.h.
  // Release debug symbols.
  'dSYMs',
  'Flutter.framework.dSYM',
  'Contents',
  'Resources',
  'DWARF',
  'Relocations',
  'Flutter.yml',
];
