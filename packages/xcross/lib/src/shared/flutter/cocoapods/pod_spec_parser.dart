// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_spec.dart';
import 'package:xcross/src/shared/flutter/errors.dart';

part 'pod_spec_ruby.dart';

typedef _Fields = Map<String, Object?>;

/// Reads declarative iOS inputs without loading or running the pod's Ruby.
@internal
PodSpec parsePodSpec(
  String source, {
  required String path,
  Set<String> subspecs = const {},
}) {
  try {
    final Object? data =
        source.trimLeft().startsWith('{') || path.endsWith('.json')
        ? jsonDecode(source)
        : _ruby(source);
    final fields = _map(data, 'podspec');
    final name = _text(fields['name'], 'name');
    final inputs = PodSpecInputs();
    // A root request contributes defaults even alongside explicit subspecs.
    if (subspecs.length > 1 && subspecs.contains(name)) {
      inputs._visit(fields, const {});
    }
    inputs._visit(fields, {
      for (final sub in subspecs)
        if (sub != name)
          if (sub.startsWith('$name/')) sub.substring(name.length + 1) else sub,
    });
    // A subspec can depend on a sibling. Resolve that edge locally rather
    // than asking the external resolver to reselect this pod without defaults.
    final followed = <String>{};
    while (true) {
      final siblings = inputs._dependencies.keys
          .where((key) => key.startsWith('$name/') && !followed.contains(key))
          .toSet();
      if (siblings.isEmpty) break;
      followed.addAll(siblings);
      inputs._visit(fields, {
        for (final key in siblings) key.substring(name.length + 1),
      });
    }
    for (final key in followed) {
      inputs._dependencies.remove(key);
    }
    return inputs.build(name);
  } on FormatException catch (error) {
    throw FlutterBuildError('Cannot parse podspec $path: ${error.message}');
  }
}

Never _unsupported(String key) => throw FormatException(
  'Missing or unsupported dynamic $key. Use literal build inputs or provide a resolved .podspec.json.',
);

_Fields _map(Object? value, String key) =>
    value is _Fields ? value : _unsupported(key);
String _text(Object? value, String key) => switch (value) {
  final String s when s.isNotEmpty => s,
  final num n => '$n',
  _ => _unsupported(key),
};
List<String> _strings(Object? value, String key) => value is List<Object?>
    ? [for (final item in value) _text(item, key)]
    : [_text(value, key)];

@internal
final class PodSpecInputs {
  final _visited = Set<_Fields>.identity();
  final _lists = <String, List<String>>{};
  final _values = <String, String>{};
  final _dependencies = <String, List<String>>{};
  final _bundles = <String, List<String>>{};
  final _config = <String, String>{};
  bool _arc = true;

  // Selection is relative to each parent. Explicit requests replace defaults,
  // but still inherit every ancestor's common and iOS settings.
  void _visit(_Fields node, Set<String> requested) {
    if (_visited.add(node)) {
      _merge(node);
      if (node.containsKey('ios')) _merge(_map(node['ios'], 'ios'));
    }
    final children = <String, _Fields>{};
    if (node.containsKey('subspecs')) {
      final raw = node['subspecs'];
      if (raw is! List<Object?>) _unsupported('subspecs');
      for (final entry in raw) {
        final child = _map(entry, 'subspec');
        children[_text(child['name'], 'subspec name')] = child;
      }
    }
    final defaults = node['default_subspecs'] ?? node['default_subspec'];
    final selected = requested.isNotEmpty
        ? requested
        : defaults == null
        ? children.keys
        : _strings(
            defaults,
            'default_subspecs',
          ).where((s) => s != 'none' && s != ':none');
    final paths = <String, Set<String>>{};
    for (final sub in selected) {
      final first = sub.split('/').first;
      final tail = paths.putIfAbsent(first, () => <String>{});
      if (first != sub) tail.add(sub.substring(first.length + 1));
    }
    for (final entry in paths.entries) {
      final child = children[entry.key];
      if (child == null) throw FormatException('Unknown subspec ${entry.key}');
      // A direct request also selects this child's defaults, even when
      // another path explicitly selects one of its descendants.
      if (entry.value.isNotEmpty && selected.contains(entry.key)) {
        _visit(child, const {});
      }
      _visit(child, entry.value);
    }
  }

  void _merge(_Fields fields) {
    for (final entry in fields.entries) {
      final key = _aliases[entry.key] ?? entry.key;
      final value = entry.value;
      if (_listFields.contains(key)) {
        (_lists[key] ??= []).addAll(_strings(value, key));
        continue;
      }
      switch (key) {
        case 'script_phase':
        case 'script_phases':
        case 'prepare_command':
          if (value is! List<Object?> || value.isNotEmpty) {
            throw FormatException(
              'Unsupported $key: xcross does not execute pod scripts.',
            );
          }
        case 'module_name':
        case 'header_dir':
        case 'header_mappings_dir':
        case 'deployment_target':
          _values[key] = _text(value, key);
        case 'version':
          if (value != _dynamicValue) _values[key] = _text(value, key);
        case 'swift_versions':
        case 'swift_version':
          final versions = _strings(value, key);
          if (versions.isNotEmpty) _values['swift_version'] = versions.last;
        case 'platforms':
          final platforms = _map(value, key);
          if (platforms.containsKey('ios')) {
            _values['deployment_target'] = _text(platforms['ios'], key);
          }
        case 'platform':
          final parts = _strings(value, key);
          if (parts.length == 2 && parts.first == 'ios') {
            _values['deployment_target'] = parts.last;
          }
        case 'requires_arc':
          if (value is! bool) _unsupported(key);
          _arc = value;
        case 'pod_target_xcconfig':
        case 'xcconfig':
          _map(value, key).forEach((k, v) {
            _config[k] = _strings(v, key).join(' ');
          });
        case 'dependencies':
        case 'resource_bundles':
          final target = key == 'dependencies' ? _dependencies : _bundles;
          _map(value, key).forEach((k, v) {
            (target[k] ??= []).addAll(_strings(v, '$key $k'));
          });
      }
    }
  }

  PodSpec build(String name) => PodSpec(
    name: name,
    version: _values['version'],
    moduleName: _values['module_name'],
    deploymentTarget: _values['deployment_target'],
    swiftVersion: _values['swift_version'],
    sourceFiles: _lists['source_files'] ?? const [],
    excludeFiles: _lists['exclude_files'] ?? const [],
    publicHeaders: _lists['public_header_files'] ?? const [],
    privateHeaders: _lists['private_header_files'] ?? const [],
    headerMappingsDir: _values['header_mappings_dir'],
    headerDir: _values['header_dir'],
    frameworks: _lists['frameworks'] ?? const [],
    weakFrameworks: _lists['weak_frameworks'] ?? const [],
    libraries: _lists['libraries'] ?? const [],
    compilerFlags: _lists['compiler_flags'] ?? const [],
    requiresArc: _arc,
    xcconfig: _config,
    dependencies: _dependencies,
    resources: _lists['resources'] ?? const [],
    resourceBundles: _bundles,
    vendoredFrameworks: _lists['vendored_frameworks'] ?? const [],
    vendoredLibraries: _lists['vendored_libraries'] ?? const [],
  );
}

const _aliases = {
  'framework': 'frameworks',
  'weak_framework': 'weak_frameworks',
  'library': 'libraries',
  'resource': 'resources',
  'resource_bundle': 'resource_bundles',
  'vendored_framework': 'vendored_frameworks',
  'vendored_library': 'vendored_libraries',
  'source_file': 'source_files',
  'exclude_file': 'exclude_files',
  'public_header_file': 'public_header_files',
  'private_header_file': 'private_header_files',
};
const _listFields = {
  'source_files',
  'exclude_files',
  'public_header_files',
  'private_header_files',
  'frameworks',
  'weak_frameworks',
  'libraries',
  'compiler_flags',
  'resources',
  'vendored_frameworks',
  'vendored_libraries',
};
