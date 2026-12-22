// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/flutter/build/ios_engine_cache.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';

/// `dn precache` on Windows lowercases even the binary and Info.plist. Those
/// spellings would survive a normal copy into the case-sensitive iOS bundle.
/// Give Pods, the Runner and the app one correctly named slice, leaving the
/// SDK (including its AOT compiler) and the shared Flutter cache untouched.
@internal
Future<String> prepareDartNativeEngine<T extends PlatformHostInterface>(
  FlutterBuildRuntime<T> runtime,
  IosEngineCache<T> engine,
  String projectRoot,
) async {
  final source = engine.checkSdkArtifacts();
  if (!source.folded) return engine.flutterXcframework;

  final paths = runtime.host.paths.context;
  final fs = runtime.host.fileSystem;
  final slice = paths.dirname(source.framework);
  // The umbrella header still spells the SDK's imports correctly. Only take
  // basenames, never paths, from its contents.
  final umbrella = fs.file(
    paths.join(source.framework, 'headers', 'flutter.h'),
  );
  final imports = umbrella.existsSync() ? await umbrella.readAsString() : '';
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
    canonicalNames: [
      ..._engineNames,
      for (final match in RegExp(
        r'#import\s+"(Flutter\w+\.h)"',
      ).allMatches(imports))
        match[1]!,
    ],
  );
  final root = paths.dirname(slice);
  for (final name in const ['Info.plist', 'info.plist']) {
    final plist = fs.file(paths.join(root, name));
    if (!plist.existsSync()) continue;
    await plist.copy(fs.file(paths.join(staged, 'Info.plist')).path);
    break;
  }
  return staged;
}

// Names referenced by the XCFramework, Clang module and debug symbol bundle.
const _engineNames = [
  'Flutter.framework',
  'Flutter',
  'Info.plist',
  'PrivacyInfo.xcprivacy',
  'Modules',
  'Headers',
  'Flutter.h',
  // Shipped alongside the umbrella header but not imported by it.
  'FlutterHourFormat.h',
  'dSYMs',
  'Flutter.framework.dSYM',
  'Contents',
  'Resources',
  'DWARF',
  'Relocations',
  'Flutter.yml',
];
