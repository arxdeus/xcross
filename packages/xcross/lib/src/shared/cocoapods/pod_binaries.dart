// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/cocoapods/pod_module_maps.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/builder/xcframework_resolver.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

typedef PodBinaries = ({
  List<String> libraries,
  List<String> linkFlags,
  List<String> frameworkPaths,
  List<String> headerPaths,
  List<String> moduleMaps,
  List<String> embedFrameworks,
});

/// Resolve the selected aggregate's vendored inputs without running pod scripts.
PodBinaries podBinaries<T extends PlatformHostInterface>({
  required SwiftAppTarget<T> platform,
  required PbxProject project,
  required String root,
  required String aggregateId,
  required String configuration,
  String enginePod = 'Flutter',
}) {
  final paths = platform.host.paths.context;
  final fs = platform.host.fileSystem;
  final pods = paths.absolute(root);
  final libraries = <String>{};
  final bundles = <String>{};
  final scripts = <String>{};
  String expand(String raw) {
    var value = raw.trim().replaceAll(r'\ ', ' ');
    for (final key in [
      'PODS_ROOT',
      'SRCROOT',
      'SOURCE_ROOT',
      'PROJECT_DIR',
      'CONFIGURATION',
    ]) {
      final replacement = key == 'CONFIGURATION' ? configuration : pods;
      value = value
          .replaceAll('\$($key)', replacement)
          .replaceAll('\${$key}', replacement)
          .replaceAll('\$$key', replacement);
    }
    return paths.normalize(paths.join(pods, value));
  }

  void input(String value) {
    final path = expand(value);
    if (path.endsWith('.xcframework')) bundles.add(path);
    if (path.endsWith('-xcframeworks.sh')) scripts.add(path);
  }

  for (final id in project.topologicalBuildOrder(aggregateId)) {
    final target = project.targetById(id)!;
    final name = target.string('name');
    if (name == enginePod ||
        project.productTypeOf(target) == PbxProductType.bundle) {
      continue;
    }
    for (final path in project.buildPhaseFiles(
      target,
      'PBXFrameworksBuildPhase',
      paths: paths,
    )) {
      if (path.endsWith('.a')) {
        final archive = expand(path);
        if (fs.file(archive).existsSync()) libraries.add(archive);
      } else {
        input(path);
      }
    }
    if (name != null) {
      scripts.add(
        paths.join(pods, 'Target Support Files', name, '$name-xcframeworks.sh'),
      );
    }
    for (final phase in project.shellScriptPhasesForTarget(id)) {
      if (phase.name != '[CP] Copy XCFrameworks' &&
          !phase.shellScript.contains('-xcframeworks.sh')) {
        continue;
      }
      phase.inputPaths.forEach(input);
      for (final raw in phase.inputFileListPaths) {
        final list = fs.file(expand(raw));
        if (list.existsSync()) list.readAsLinesSync().forEach(input);
      }
      for (final match in _scriptPath.allMatches(phase.shellScript)) {
        input(match[1]!);
      }
    }
  }
  for (final script in scripts) {
    final file = fs.file(script);
    if (!file.existsSync()) continue;
    for (final line in file.readAsLinesSync()) {
      final match = _install.firstMatch(line);
      if (match != null) bundles.add(expand(match[1]!));
    }
  }
  final resolver = XcframeworkResolver(fileSystem: fs, paths: paths);
  final frameworks = <String>{};
  final names = <String>{};
  final headers = <String>{};
  final maps = <String>{};
  final embed = <String>{};
  void moduleMap(String dir) {
    final path = paths.join(dir, 'module.modulemap');
    final map = fs.file(path);
    if (!map.existsSync()) return;
    // Clang rejects names like gRPC-C++, so nothing can import such a module.
    // Xcode never reads its map, while passing it here fails every pod.
    final text = utf8.decode(map.readAsBytesSync(), allowMalformed: true);
    if (isParsableModuleMap(text)) maps.add(path);
  }

  for (final bundle in bundles) {
    final slice = resolver.resolve(bundle, target: platform);
    final library = slice.libraryPath;
    if (!fs.file(slice.binaryPath).existsSync()) {
      throw XcrossError(
        'Missing CocoaPods XCFramework binary: ${slice.binaryPath}',
      );
    }
    if (slice.kind == XcframeworkSliceKind.framework) {
      frameworks.add(paths.dirname(library));
      names.add(paths.basenameWithoutExtension(library));
      final dir = paths.join(library, 'Headers');
      if (fs.directory(dir).existsSync()) headers.add(dir);
      moduleMap(paths.join(library, 'Modules'));
    } else {
      libraries.add(library);
    }
    if (slice.isDynamicBinary) embed.add(library);
    if (slice.headersPath case final dir?) {
      headers.add(dir);
      moduleMap(dir);
    }
  }
  return (
    libraries: libraries.toList(),
    linkFlags: [
      for (final name in names) ...['-framework', name],
    ],
    frameworkPaths: frameworks.toList(),
    headerPaths: headers.toList(),
    moduleMaps: maps.toList(),
    embedFrameworks: embed.toList(),
  );
}

final _scriptPath = RegExp(r'''["']([^"'\n]+-xcframeworks\.sh)["']''');
final _install = RegExp(
  r'''^\s*install_xcframework\s+["']?([^"']+?\.xcframework)(?:["']|\s|$)''',
);
