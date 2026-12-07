// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/config/config.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/runtime/version.dart';
import 'package:yaml/yaml.dart';

/// One setup script entry of a manager manifest.
@internal
final class SetupManager {
  const SetupManager({
    required this.name,
    required this.hosts,
    required this.script,
    this.detect = const [],
    this.fallback = false,
    this.interpreter,
  });

  final String name;
  final List<String> hosts;
  final List<String> detect;
  final bool fallback;
  final String script;

  /// Command and arguments the script path is appended to; null derives it
  /// from the script's extension.
  final List<String>? interpreter;
}

/// The list of setup scripts `xcross setup` chooses from (see
/// `setup/managers.yaml`).
@internal
final class SetupManifest {
  const SetupManifest({required this.source, required this.managers});

  factory SetupManifest.parse(String contents, {required String source}) {
    Object? document;
    try {
      document = loadYaml(contents);
    } on YamlException catch (error) {
      throw XcrossError('Invalid setup manifest $source: ${error.message}');
    }
    Never invalid(String message) =>
        throw XcrossError('Invalid setup manifest $source: $message');
    if (document is! YamlMap || document['managers'] is! YamlList) {
      invalid('expected a `managers` list');
    }
    List<String> strings(Object? value, String field, int index) {
      if (value == null) return const [];
      if (value is! YamlList || value.any((item) => item is! String)) {
        invalid('managers[$index].$field must be a list of strings');
      }
      return List.unmodifiable(value.cast<String>());
    }

    final managers = <SetupManager>[];
    final seen = <(String, String)>{};
    final entries = document['managers'] as YamlList;
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      if (entry is! YamlMap) invalid('managers[$i] must be a map');
      final name = entry['name'];
      final script = entry['script'];
      final fallback = entry['fallback'] ?? false;
      if (name is! String || name.trim().isEmpty) {
        invalid('managers[$i].name must be a non-empty string');
      }
      if (script is! String || script.trim().isEmpty) {
        invalid('managers[$i].script must be a non-empty string');
      }
      if (fallback is! bool) invalid('managers[$i].fallback must be a bool');
      final interpreter = entry['interpreter'] == null
          ? null
          : strings(entry['interpreter'], 'interpreter', i);
      if (interpreter != null &&
          (interpreter.isEmpty || interpreter.first.trim().isEmpty)) {
        invalid('managers[$i].interpreter must name a command');
      }
      final hosts = strings(entry['hosts'], 'hosts', i);
      for (final os in hosts) {
        if (!seen.add((os, name))) {
          invalid('managers[$i].name "$name" is listed twice for $os');
        }
      }
      managers.add(
        SetupManager(
          name: name,
          hosts: hosts,
          detect: strings(entry['detect'], 'detect', i),
          fallback: fallback,
          script: script,
          interpreter: interpreter,
        ),
      );
    }
    return SetupManifest(source: source, managers: List.unmodifiable(managers));
  }

  /// The manifest of the release this binary was built from; development
  /// builds follow `main`.
  static const defaultSource =
      'https://raw.githubusercontent.com/arxdeus/xcross/'
      '${XcrossVersion.isReleased ? 'v${XcrossVersion.current}' : 'main'}'
      '/setup/managers.yaml';

  final String source;
  final List<SetupManager> managers;

  List<SetupManager> forHost(String os) => [
    for (final manager in managers)
      if (manager.hosts.contains(os)) manager,
  ];

  /// Entries for [os] whose `detect` executables are all found, in
  /// preference order. Fallbacks only when no other entry is available.
  Future<List<SetupManager>> available(
    String os,
    Future<bool> Function(String executable) isInstalled,
  ) async {
    final detected = <SetupManager>[];
    for (final manager in forHost(os)) {
      var found = true;
      for (final executable in manager.detect) {
        if (!await isInstalled(executable)) {
          found = false;
          break;
        }
      }
      if (found) detected.add(manager);
    }
    final preferred = [
      for (final manager in detected)
        if (!manager.fallback) manager,
    ];
    return preferred.isNotEmpty ? preferred : detected;
  }

  /// Absolute path or URL of [manager]'s script; relative scripts resolve
  /// against this manifest's location.
  String scriptSource(SetupManager manager, p.Context context) {
    final script = manager.script;
    if (XcrossConfig.remoteSetupScriptUri(script) != null) return script;
    if (XcrossConfig.remoteSetupScriptUri(source) case final uri?) {
      final resolved = Uri.tryParse(script.replaceAll(r'\', '/'));
      final remote = resolved == null ? null : uri.resolveUri(resolved);
      if (remote == null ||
          XcrossConfig.remoteSetupScriptUri(remote.toString()) == null) {
        throw XcrossError(
          'Invalid setup manifest $source: script of ${manager.name} must be '
          'a URL or a path relative to the manifest: $script',
        );
      }
      return remote.toString();
    }
    if (context.isAbsolute(script)) return script;
    return context.normalize(context.join(context.dirname(source), script));
  }
}
