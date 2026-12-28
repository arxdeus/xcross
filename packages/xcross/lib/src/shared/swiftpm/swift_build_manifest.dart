// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/swiftpm/artifact_filesystem.dart';
import 'package:xcross/src/shared/swiftpm/errors.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';

@internal
const swiftBuildBinaryGraphName = '.xcross-binary-frameworks.json';

@internal
final class SwiftBuildManifest {
  const SwiftBuildManifest({
    this.staticLinkArguments,
    this.archiveObjects = const [],
    this.moduleMapFiles = const [],
    this.headerSearchPaths = const [],
  });
  final List<String>? staticLinkArguments;
  final List<String> archiveObjects;
  final List<String> moduleMapFiles;
  final List<String> headerSearchPaths;
}

/// Link arguments and module maps for the requested products.
@internal
Future<SwiftBuildManifest> readSwiftBuildManifest(
  SwiftPmArtifactFileSystem fileSystem,
  String targetOutputDir, {
  String? productName,
  String? staticLinkPlanProduct,
  Set<String> promotedProducts = const {},
}) async {
  final out = p.dirname(p.dirname(targetOutputDir));
  final data = p.join(out, 'Intermediates.noindex', 'XCBuildData');
  final directory = fileSystem.directory(data);
  if (!directory.existsSync()) return const SwiftBuildManifest();
  final files = <({File file, DateTime modified})>[];
  await for (final entry in directory.list(followLinks: false)) {
    if (entry is! Directory || !entry.path.endsWith('.xcbuilddata')) continue;
    final file = fileSystem.file(
      p.join(data, p.basename(entry.path), 'manifest.json'),
    );
    final stat = file.statSync();
    if (stat.type == FileSystemEntityType.file) {
      files.add((file: file, modified: stat.modified));
    }
  }
  files.sort((a, b) => b.modified.compareTo(a.modified));
  final products = p.absolute(fileSystem.processPath(targetOutputDir));
  final plan = 'lib$staticLinkPlanProduct.dylib';
  final wanted = <String>{
    if (staticLinkPlanProduct != null) plan,
    for (final name in promotedProducts) 'lib$name.dylib',
  };
  final links = <String, List<String>>{};
  final archiveObjects = <String>{};
  final frameworkInputs = <String>{};
  final maps = <String>{};
  final headers = <String>{};
  final targets = <String>{};
  var needsMainProduct = staticLinkPlanProduct == null;
  for (final candidate in files) {
    final json = await _readJson(candidate.file);
    if (json is! Map || json['commands'] is! Map) continue;
    final commands = json['commands'] as Map<String, Object?>;
    var selected = false;
    for (final command in commands.values.whereType<Map<String, Object?>>()) {
      final args = command['args'];
      if (args is! List || args.isEmpty || !args.every((a) => a is String)) {
        continue;
      }
      final index = args.indexOf('-o');
      if (index < 0 || index + 1 >= args.length) continue;
      final output = args[index + 1] as String;
      // Release builds for the simulator are universal: each slice is linked in
      // its own directory before `lipo` writes the product.
      final isSlice = p
          .split(p.dirname(output))
          .join('/')
          .endsWith('/Objects-normal/arm64/Binary');
      if (!isSlice && !p.equals(p.dirname(output), products)) continue;
      final name = p.basename(output);
      if (wanted.remove(name)) {
        links[name] = args.cast<String>();
        // The link command lists its object inputs individually, even when
        // the driver receives a response file with escaped paths.
        final inputs = command['inputs'];
        if (name == plan && inputs is List<Object?>) {
          for (final input in inputs.whereType<String>()) {
            if (input.endsWith('.o') && p.equals(p.dirname(input), products)) {
              archiveObjects.add(input);
            } else if (input.contains('.framework')) {
              frameworkInputs.add(input);
            }
          }
        }
        selected = true;
      }
      if (needsMainProduct &&
          (productName == null ||
              name == productName ||
              name == 'lib$productName.dylib')) {
        needsMainProduct = false;
        selected = true;
      }
    }
    if (!selected) continue;
    for (final entry in commands.entries) {
      final command = entry.value;
      if (command is! Map) continue;
      final match = _target.firstMatch(entry.key);
      if (match != null) targets.add(match[1]!);
      final outputs = command['outputs'];
      if (outputs is List) {
        for (final path in outputs.whereType<String>()) {
          if (path.endsWith('.modulemap') &&
              p.basename(p.dirname(path)).startsWith('GeneratedModuleMaps')) {
            maps.add(path);
          }
        }
      }
      final args = command['args'];
      if (args is List) maps.addAll(_explicitMaps(args));
    }
    if (wanted.isEmpty && !needsMainProduct) break;
  }
  final pif = await _readJson(
    fileSystem.file(p.join(p.dirname(out), 'manifest.pif')),
  );
  if (pif is List) {
    for (final item in pif.whereType<Map<String, Object?>>()) {
      final contents = item['contents'];
      if (contents is Map && targets.contains(contents['guid'])) {
        final configurations = contents['buildConfigurations'];
        maps.addAll(_explicitMaps(configurations));
        // SwiftPM exports publicHeadersPath to dependents here. The target's
        // own buildSettings can also contain private header search paths.
        if (configurations is! List<Object?>) continue;
        for (final config in configurations) {
          if (config case {
            'impartedBuildProperties': {
              'buildSettings': {
                'HEADER_SEARCH_PATHS': final List<Object?> paths,
              },
            },
          }) {
            headers.addAll(paths.whereType<String>().where(p.isAbsolute));
          }
        }
      }
    }
  }
  final available = <String>[];
  for (final path in maps) {
    final file = fileSystem.file(path);
    if (!file.existsSync()) continue;
    if (p.basename(p.dirname(path)).startsWith('GeneratedModuleMaps') &&
        (await file.readAsString()).contains('-Swift.h"')) {
      continue;
    }
    available.add(fileSystem.processPath(path));
  }
  final args = links[plan];
  final flags = args == null
      ? null
      : swiftPmDependencyFlags(_normalizeLibraries(args, products), p.context);
  if (flags != null && args != null) {
    final graph = fileSystem.file(
      p.join(targetOutputDir, swiftBuildBinaryGraphName),
    );
    final binaries = <String, String>{};
    if (graph.existsSync()) {
      final byTarget = await _readJson(graph);
      if (byTarget is! Map<String, Object?>) return const SwiftBuildManifest();
      for (final object in archiveObjects) {
        final slices = byTarget[p.basenameWithoutExtension(object)];
        if (slices == null) continue;
        if (slices is! List<Object?>) return const SwiftBuildManifest();
        for (final slice in slices) {
          if (slice is! String ||
              !p.isAbsolute(slice) ||
              !p.dirname(slice).endsWith('.xcframework')) {
            return const SwiftBuildManifest();
          }
          binaries[p.basenameWithoutExtension(p.dirname(slice))] = slice;
        }
      }
    }
    _addFrameworks(flags, args, products, frameworkInputs, binaries);
    if (links.values.any(swiftPmUsesDynamicLookup)) {
      flags.add('-no_fixup_chains');
    }
  }
  return SwiftBuildManifest(
    staticLinkArguments: flags,
    archiveObjects: archiveObjects.toList(),
    moduleMapFiles: available..sort(),
    headerSearchPaths: headers.map(fileSystem.processPath).toList(),
  );
}

void _addFrameworks(
  List<String> flags,
  List<String> args,
  String products,
  Set<String> inputs,
  Map<String, String> frameworks,
) {
  for (final input in inputs.followedBy(args)) {
    if (!input.contains('.framework')) continue;
    final name = p.basename(input);
    if (p.equals(input, p.join(products, '$name.framework', name))) {
      frameworks[name] = products;
    }
  }

  // Never upgrade a weak dependency or repeat a force-loaded binary.
  final linker = flags.where((arg) => arg != '-Xlinker').toList();
  final searches = <String>{};
  for (var i = 0; i < linker.length; i++) {
    final flag = linker[i];
    if (flag.startsWith('-F') && flag.length > 2) {
      searches.add(flag.substring(2));
    } else if (i + 1 < linker.length) {
      switch (flag) {
        case '-F':
          searches.add(linker[++i]);
        case '-framework' || '-weak_framework':
          frameworks.remove(linker[++i]);
        case '-force_load' || '-weak_library':
          frameworks.remove(p.basename(linker[++i]));
      }
    }
  }
  for (final MapEntry(key: name, value: path) in frameworks.entries) {
    if (searches.add(path)) flags.add('-F$path');
    flags.addAll(['-framework', name]);
  }
}

/// Keep only resolved slices belonging to each target's frameworks phase.
@internal
String swiftBuildBinaryGraph(String source, Set<String> resolvedSlices) {
  final Object? pif;
  try {
    pif = jsonDecode(source);
  } on FormatException {
    throw SwiftPmError('Invalid SwiftPM package graph.');
  }
  if (pif is! List<Object?>) {
    throw SwiftPmError('Invalid SwiftPM package graph.');
  }
  final slices = {
    for (final slice in resolvedSlices) p.normalize(p.dirname(slice)): slice,
  };
  final files = <String, String>{};
  final graph = <String, List<String>>{};
  void visit(Object? node) {
    if (node is! Map<String, Object?>) return;
    if (node case {
      'guid': final String id,
      'path': final String path,
    } when path.endsWith('.xcframework')) {
      if (slices[p.normalize(path)] case final slice?) files[id] = slice;
    }
    if (node['children'] case final List<Object?> children) {
      children.forEach(visit);
    }
  }

  for (final item in pif.whereType<Map<String, Object?>>()) {
    final target = item['contents'];
    if (target is! Map<String, Object?>) continue;
    visit(target['groupTree']);
  }
  for (final item in pif.whereType<Map<String, Object?>>()) {
    final target = item['contents'];
    if (target is! Map<String, Object?>) continue;
    final name = target['name'];
    final phases = target['buildPhases'];
    if (name is! String || phases is! List<Object?>) continue;
    for (final phase in phases.whereType<Map<String, Object?>>()) {
      final entries = phase['buildFiles'];
      if (phase['type'] != 'com.apple.buildphase.frameworks' ||
          entries is! List<Object?>) {
        continue;
      }
      for (final file in entries.whereType<Map<String, Object?>>()) {
        final slice = files[file['fileReference']];
        if (slice == null ||
            !_matchesPlatformFilters(slice, file['platformFilters'])) {
          continue;
        }
        (graph[name] ??= []).add(slice);
      }
    }
  }
  return jsonEncode(graph);
}

bool _matchesPlatformFilters(String slice, Object? filters) {
  if (filters is! List<Object?> || filters.isEmpty) return true;
  // XCFramework identifiers are <platform>-<architectures>[-<variant>].
  final parts = p.basename(slice).split('-');
  final variant = parts.length > 2 ? parts.last : '';
  return filters.whereType<Map<String, Object?>>().any(
    (filter) =>
        filter['platform'] == parts.first &&
        (filter['environment'] ?? '') == variant,
  );
}

List<String> _normalizeLibraries(List<String> args, String products) {
  // Swift Build's early link stubs still advertise loose dylib install names.
  // App links must resolve the products whose IDs now name embedded frameworks.
  final eager = p.join(
    p.dirname(p.dirname(products)),
    'Intermediates.noindex',
    'EagerLinkingTBDs',
    p.basename(products),
  );
  final result = <String>[];
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '-o') {
      i++;
      continue;
    }
    if ((arg.startsWith('-L') || arg.startsWith('-F')) &&
        (i == 0 ||
            !const {'-Xcc', '-Xfrontend', '-Xlinker'}.contains(args[i - 1]))) {
      if (arg.length > 2 && p.equals(arg.substring(2), eager)) continue;
      if (arg.length == 2 &&
          i + 1 < args.length &&
          p.equals(args[i + 1], eager)) {
        i++;
        continue;
      }
    }
    if (i > 0 &&
        arg.endsWith('.dylib') &&
        p.basename(arg).startsWith('lib') &&
        p.equals(p.dirname(arg), products) &&
        args[i - 1] != '-Xlinker') {
      result.add('-l${p.basenameWithoutExtension(arg).substring(3)}');
    } else {
      result.add(arg);
    }
  }
  return result;
}

final _target = RegExp('-(PACKAGE-TARGET:[^:]+)-SDKROOT:');

Iterable<String> _explicitMaps(Object? value) sync* {
  const prefix = '-fmodule-map-file=';
  if (value is String && value.startsWith(prefix)) {
    final path = value.substring(prefix.length);
    if (p.isAbsolute(path)) yield path;
  } else if (value is List) {
    for (final child in value) {
      yield* _explicitMaps(child);
    }
  } else if (value is Map) {
    yield* _explicitMaps(value.values.toList());
  }
}

Future<Object?> _readJson(File file) async {
  try {
    return jsonDecode(await file.readAsString());
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}
