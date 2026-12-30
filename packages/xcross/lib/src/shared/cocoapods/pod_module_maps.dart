// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

final _commentOrString = RegExp(r'"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*[\s\S]*?\*/');

/// Whether clang can tokenize [moduleMap]. A name such as `gRPC-C++` makes it
/// reject the file, and with it every compilation that names the file.
bool isParsableModuleMap(String moduleMap) {
  final code = moduleMap.replaceAllMapped(
    _commentOrString,
    (match) => match[0]!.startsWith('"') ? 'string' : ' ',
  );
  return !_strayToken.hasMatch(code);
}

final _strayToken = RegExp(r'[^\w\s{}\[\],.*!#$\u0080-\uffff]|\bmodule\s+\d');

final _umbrellaHeader = RegExp(r'\bumbrella\s+header\s+"([^"]+)"');
final _declaredHeader = RegExp(r'\bheader\s+"([^"]+)"');
final _inferredSubmodules = RegExp(
  r'(?:\bexplicit\s+)?\bmodule\s*\*\s*(?:\[[^\]]*\]\s*)*\{[^{}]*\}',
);

/// Makes the module of a folder of forwarding headers a single unit.
///
/// `module * { export * }` infers a submodule per forwarder. The real headers
/// import each other past the forwarders, so a declaration belongs to whichever
/// submodule reached it first and is hidden from importers of the others.
///
/// [staged] maps each forwarder, relative to the map and with `/`, to its real
/// header. Headers the umbrella does not reach stay textual, which is how clang
/// treats an inferred submodule missing from the umbrella.
String mergeInferredSubmodules(
  String moduleMap, {
  required String module,
  required Map<String, String> staged,
  required HostFileSystemInterface fileSystem,
  required p.Context paths,
}) {
  final text = moduleMap.replaceAllMapped(
    _commentOrString,
    (match) => match[0]!.startsWith('"') ? match[0]! : ' ',
  );
  final umbrellas = _umbrellaHeader.allMatches(text).toList();
  if (umbrellas.length != 1 ||
      _inferredSubmodules.allMatches(text).length != 1) {
    return moduleMap;
  }
  final umbrella = umbrellas.single[1]!;
  if (!staged.containsKey(umbrella)) return moduleMap;
  final reached = _reachableHeaders(
    umbrella,
    module: module,
    staged: staged,
    fs: fileSystem,
    paths: paths,
  );
  final declared = {
    for (final match in _declaredHeader.allMatches(text)) match[1]!,
  };
  final textual = [
    for (final name in staged.keys)
      if (!reached.contains(name) && !declared.contains(name))
        '  textual header "$name"',
  ];
  return text.replaceFirst(_inferredSubmodules, '\n${textual.join('\n')}\n');
}

final _import = RegExp(
  r'^[ \t]*#[ \t]*(?:import|include)[ \t]*(?:"([^"\n]+)"|<([^>\n]+)>)',
  multiLine: true,
);

Set<String> _reachableHeaders(
  String umbrella, {
  required String module,
  required Map<String, String> staged,
  required HostFileSystemInterface fs,
  required p.Context paths,
}) {
  final names = {
    for (final MapEntry(:key, :value) in staged.entries)
      paths.normalize(value): key,
  };
  final reached = {umbrella};
  final visited = <String>{};
  final queue = [paths.normalize(staged[umbrella]!)];
  while (queue.isNotEmpty) {
    final path = queue.removeLast();
    if (!visited.add(path)) continue;
    final file = fs.file(path);
    if (!file.existsSync()) continue;
    final name = names[path];
    // Latin-1 because older pods have headers that are not valid UTF-8.
    final text = latin1.decode(file.readAsBytesSync());
    for (final match in _import.allMatches(text)) {
      final target = match[1] ?? match[2]!;
      if (match[1] != null) {
        final sibling = paths.normalize(
          paths.join(paths.dirname(path), target),
        );
        if (names.containsKey(sibling) || fs.file(sibling).existsSync()) {
          if (names[sibling] case final header?) reached.add(header);
          queue.add(sibling);
          continue;
        }
      }
      for (final candidate in [
        if (name != null) p.posix.join(p.posix.dirname(name), target),
        if (target.startsWith('$module/')) target.substring(module.length + 1),
        target,
      ]) {
        final header = p.posix.normalize(candidate);
        if (staged[header] case final real?) {
          reached.add(header);
          queue.add(paths.normalize(real));
          break;
        }
      }
    }
  }
  return reached;
}
