// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_resolver_cache.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_spec.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_spec_parser.dart';
import 'package:yaml/yaml.dart';

/// Resolve metadata first, so a later constraint can replace a version without
/// downloading obsolete sources or retaining its dependencies.
/// Returns additional pods and replacements for roots with extra subspecs.
/// [pluginNames] identifies plugins provided by SwiftPM instead of CocoaPods.
@internal
Future<List<PodInput>> resolvePodDependencies({
  required HostFileSystemInterface fileSystem,
  required http.Client Function() createHttpClient,
  required String projectRoot,
  required String cacheRoot,
  required List<PodInput> pods,
  required Set<String> pluginNames,
  Map<String, ({String text, String path})> localSpecs = const {},
  Map<String, String> aliases = const {},
}) async {
  final roots = {for (final pod in pods) pod.spec.name: pod};
  final ios = p.join(projectRoot, 'ios');
  final cache = PodResolverCache(
    fileSystem,
    p.join(cacheRoot, 'cocoapods'),
    createHttpClient: createHttpClient,
  );
  final selected = <String, PodSelection>{};
  Map<String, String>? pins;
  Map<String, String>? manifest;
  for (var round = 0; round < 64; round++) {
    // Every discovered plugin is itself a root request, even if another
    // consumer only asks for one of its non-default subspecs.
    final requests = {
      for (final name in roots.keys) name: PodRequest()..subspecs.add(name),
    };
    final pending = [
      for (final pod in pods) selected[pod.spec.name]?.spec ?? pod.spec,
    ];
    for (var i = 0; i < pending.length; i++) {
      final spec = pending[i];
      for (final entry in spec.dependencies.entries) {
        final base = entry.key.split('/').first;
        final name = aliases[base] ?? base;
        if (base == 'Flutter' || pluginNames.contains(base)) continue;
        if (!RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_.+-]*$').hasMatch(name) ||
            name.endsWith('.')) {
          throw XcrossError('Invalid pod name: $name');
        }
        final request = requests.putIfAbsent(name, () {
          final previous = selected[name];
          if (previous != null) pending.add(previous.spec);
          return PodRequest();
        });
        request.subspecs.add('$name${entry.key.substring(base.length)}');
        request.constraints.addAll(
          entry.value
              .expand((s) => s.split(','))
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty),
        );
      }
    }
    final before = selected.length;
    selected.removeWhere((name, _) => !requests.containsKey(name));
    var changed = before != selected.length;
    for (final entry in requests.entries) {
      final name = entry.key;
      final request = entry.value;
      final key = request.key;
      if (selected[name]?.key == key) continue;
      final root = roots[name];
      if (root != null) {
        final version = root.spec.version;
        if (request.constraints.isNotEmpty &&
            (version == null || !request.accepts(version))) {
          throw XcrossError(
            'Incompatible local pod $name: got $version, required ${request.constraints}.',
          );
        }
        if (request.subspecs.length == 1) {
          if (selected.remove(name) != null) changed = true;
          continue;
        }
        final source = localSpecs[name];
        if (source == null) {
          throw XcrossError('Missing local podspec for ${request.subspecs}.');
        }
        final spec = parsePodSpec(
          source.text,
          path: source.path,
          subspecs: request.subspecs,
        );
        selected[name] = PodSelection(key, spec, root.root, source.text);
        changed = true;
        continue;
      }
      pins ??= await _pins(fileSystem, p.join(ios, 'Podfile.lock'));
      final local = p.join(ios, 'Pods', name);
      final installed = fileSystem.directory(local).existsSync();
      if (installed) {
        manifest ??= await _pins(
          fileSystem,
          p.join(ios, 'Pods', 'Manifest.lock'),
        );
      }
      final installedVersion = manifest?[name];
      final metadata = await _metadata(
        fileSystem,
        cache,
        local,
        name,
        request,
        pins[name],
        installed,
        installedVersion,
      );
      final spec = parsePodSpec(
        metadata.text,
        path: metadata.path,
        subspecs: request.subspecs,
      );
      if (spec.name != name ||
          (metadata.version != null && spec.version != metadata.version) ||
          (request.constraints.isNotEmpty &&
              (spec.version == null || !request.accepts(spec.version!))) ||
          (pins[name] != null && pins[name] != spec.version)) {
        throw XcrossError(
          'Incompatible pod $name at ${metadata.path}: got ${spec.name} ${spec.version}, required ${request.constraints}, locked ${pins[name]}. Check ios/Podfile.lock and ios/Pods.',
        );
      }
      // Podfile.lock selects a release but does not describe the installed tree.
      final reuse =
          metadata.local ||
          (installed &&
              installedVersion != null &&
              installedVersion == spec.version);
      selected[name] = PodSelection(
        key,
        spec,
        reuse ? local : null,
        metadata.text,
      );
      changed = true;
    }
    if (!changed) {
      return [
        for (final item in selected.values)
          (
            spec: item.spec,
            root: item.local ?? await cache.sources(item.spec.name, item.text),
          ),
      ];
    }
  }
  throw XcrossError(
    'CocoaPods dependencies did not converge. Supply a compatible ios/Podfile.lock.',
  );
}

@internal
final class PodSelection {
  const PodSelection(this.key, this.spec, this.local, this.text);
  final String key;
  final PodSpec spec;
  final String? local;
  final String text;
}

Future<Map<String, String>> _pins(
  HostFileSystemInterface fs,
  String path,
) async {
  final file = fs.file(path);
  if (!file.existsSync()) return {};
  final Object? document = loadYaml(await file.readAsString());
  final result = <String, String>{};
  if (document case {'PODS': final YamlList list}) {
    for (final item in list) {
      final Object? label = item is YamlMap ? item.keys.firstOrNull : item;
      if (label is! String) continue;
      final match = RegExp(
        r'^([^/ ]+)(?:/[^ ]+)? \(([^()]*)\)$',
      ).firstMatch(label);
      if (match != null) result[match[1]!] = match[2]!;
    }
  }
  return result;
}

Future<({String text, String path, String? version, bool local})> _metadata(
  HostFileSystemInterface fs,
  PodResolverCache cache,
  String local,
  String name,
  PodRequest request,
  String? pin,
  bool installed,
  String? installedVersion,
) async {
  if (pin != null && !_numeric.hasMatch(pin)) {
    throw XcrossError(
      'Unsupported Podfile.lock version for $name: $pin. Expected a numeric version.',
    );
  }
  if (installed) {
    for (final path in [
      p.join(p.dirname(local), 'Local Podspecs', '$name.podspec.json'),
      p.join(local, '$name.podspec.json'),
      p.join(local, '$name.podspec'),
    ]) {
      final file = fs.file(path);
      if (file.existsSync()) {
        final text = await file.readAsString();
        return (
          path: path,
          text: text,
          version: installedVersion ?? pin,
          local: true,
        );
      }
    }
    if (pin == null) {
      throw XcrossError(
        'Missing podspec and Podfile.lock version for installed pod $name.',
      );
    }
  }
  final shard = md5
      .convert(utf8.encode(name))
      .toString()
      .substring(0, 3)
      .split('');
  var version = pin;
  if (version == null) {
    final index = await cache.metadata(
      'all_pods_versions_${shard.join('_')}.txt',
      index: true,
    );
    final line = const LineSplitter()
        .convert(index)
        .where((s) => s.startsWith('$name/'))
        .firstOrNull;
    final versions =
        line
            ?.split('/')
            .skip(1)
            .where(_numeric.hasMatch)
            .where(request.accepts)
            .toList() ??
        [];
    versions.sort(_compare);
    version = versions.lastOrNull;
  }
  if (version == null || !request.accepts(version)) {
    throw XcrossError(
      'No matching CocoaPods version for $name ${request.constraints}${pin == null ? '' : ' (locked $pin)'}. Check ios/Podfile.lock or supply ios/Pods/$name with a podspec.',
    );
  }
  final path = 'Specs/${shard.join('/')}/$name/$version/$name.podspec.json';
  return (
    text: await cache.metadata(path),
    path: path,
    version: version,
    local: false,
  );
}

final _numeric = RegExp(r'^\d+(?:\.\d+)*$');
int _compare(String a, String b) {
  final left = a.split('.');
  final right = b.split('.');
  for (var i = 0; i < left.length || i < right.length; i++) {
    final order = int.parse(
      left.elementAtOrNull(i) ?? '0',
    ).compareTo(int.parse(right.elementAtOrNull(i) ?? '0'));
    if (order != 0) return order;
  }
  return 0;
}

@internal
final class PodRequest {
  final subspecs = <String>{};
  final constraints = <String>{};
  String get key =>
      jsonEncode([subspecs.toList()..sort(), constraints.toList()..sort()]);
  bool accepts(String version) => constraints.every((constraint) {
    final match = RegExp(
      r'^(~>|>=|<=|!=|==|=|<|>)?\s*(\d+(?:\.\d+)*)$',
    ).firstMatch(constraint);
    if (match == null || !_numeric.hasMatch(version)) {
      throw XcrossError(
        'Unsupported CocoaPods version requirement: $constraint against $version',
      );
    }
    final target = match[2]!;
    final order = _compare(version, target);
    switch (match[1]) {
      case '>':
        return order > 0;
      case '>=':
        return order >= 0;
      case '<':
        return order < 0;
      case '<=':
        return order <= 0;
      case '!=':
        return order != 0;
      case '~>':
        // ~> 1.2 permits 1.x, whereas ~> 1.2.3 permits only 1.2.x.
        final upper = target.split('.');
        if (upper.length > 1) upper.removeLast();
        upper.last = '${int.parse(upper.last) + 1}';
        return order >= 0 && _compare(version, upper.join('.')) < 0;
      default:
        return order == 0;
    }
  });
}
