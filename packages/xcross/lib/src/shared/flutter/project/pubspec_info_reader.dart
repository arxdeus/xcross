// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/models/internal/pubspec_asset.dart';
import 'package:xcross/src/shared/flutter/models/internal/pubspec_asset_transformer.dart';
import 'package:xcross/src/shared/flutter/models/internal/pubspec_font.dart';
import 'package:xcross/src/shared/flutter/models/internal/pubspec_shader.dart';
import 'package:xcross/src/shared/flutter/models/pubspec_info.dart';
import 'package:yaml/yaml.dart';

@internal
final class PubspecInfoReader {
  PubspecInfoReader(this.fileSystem, this.paths);

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  PubspecInfo loadSync(String projectRoot, {String? assetSection}) {
    final doc = _loadYamlMap(projectRoot);
    final name = _valueOf<String>(doc['name']);
    if (name == null) {
      throw FlutterBuildError('pubspec.yaml: missing "name"');
    }
    final flutter = <Object?, Object?>{
      ...?_valueOf<YamlMap>(doc['flutter']),
      if (assetSection != null) ...?_valueOf<YamlMap>(doc[assetSection]),
    };
    final direct = _directDependencies(doc);
    return PubspecInfo(
      name: name,
      defaultFlavor: _valueOf<String>(flutter['default-flavor']),
      uiSceneMigration: _valueOf<bool>(
        _valueOf<YamlMap>(flutter['config'])?['enable-uiscene-migration'],
      ),
      usesMaterialDesign: flutter['uses-material-design'] == true,
      assetEntries: _parseAssets(flutter['assets']),
      fonts: _parseFonts(flutter['fonts']),
      shaders: _parseShaders(flutter['shaders']),
      directDependencies: direct,
      dependencies: _parseDependencies(projectRoot, direct),
      version: doc['version']?.toString().trim(),
    );
  }

  /// Inspection only needs declarations, not the resolved lockfile graph.
  Set<String> directDependenciesSync(String projectRoot) =>
      _directDependencies(_loadYamlMap(projectRoot));

  static Set<String> _directDependencies(YamlMap doc) {
    final Object? node = doc['dependencies'];
    return node is YamlMap ? node.keys.whereType<String>().toSet() : <String>{};
  }

  YamlMap _loadYamlMap(String projectRoot) {
    final file = fileSystem.file(paths.join(projectRoot, 'pubspec.yaml'));
    if (!file.existsSync()) {
      throw FlutterBuildError('pubspec.yaml not found in $projectRoot');
    }
    final Object? doc;
    try {
      doc = loadYaml(file.readAsStringSync());
    } on Object catch (e) {
      // YamlException is a FormatException, not a FlutterBuildError — rethrow
      // so the CLI reports `error: <msg>` instead of dying with a stack trace.
      throw FlutterBuildError('pubspec.yaml: $e');
    }
    if (doc is! YamlMap) {
      throw FlutterBuildError('pubspec.yaml: invalid document');
    }
    return doc;
  }

  /// `assets:` entries are either bare path strings or `{path, flavors,
  /// platforms, transformers}` maps.
  static List<PubspecAsset> _parseAssets(Object? node) {
    if (node is! YamlList) return const [];
    return [
      for (final entry in node)
        if (entry is String)
          PubspecAsset(path: entry)
        else if (entry is YamlMap)
          if (_valueOf<String>(entry['path']) case final path?)
            PubspecAsset(
              path: path,
              flavors: _strings(entry['flavors']),
              platforms: _strings(entry['platforms']),
              transformers: _parseTransformers(entry['transformers'], path),
            ),
    ];
  }

  List<String> _parseDependencies(String projectRoot, Set<String> direct) {
    final lockFile = fileSystem.file(paths.join(projectRoot, 'pubspec.lock'));
    if (!lockFile.existsSync()) return direct.toList();

    final lock = loadYaml(lockFile.readAsStringSync());
    final packages = lock is YamlMap ? lock['packages'] : null;
    if (packages is! YamlMap) return direct.toList();
    return [
      for (final entry in packages.entries)
        if (entry.key is String &&
            entry.value is YamlMap &&
            (entry.value as YamlMap)['dependency'] != 'direct dev')
          entry.key as String,
    ];
  }

  static List<PubspecShader> _parseShaders(Object? node) {
    if (node is! YamlList) return const [];
    return [
      for (final entry in node)
        if (entry is String)
          PubspecShader(path: entry)
        else if (entry is YamlMap)
          if (_valueOf<String>(entry['path']) case final path?)
            PubspecShader(
              path: path,
              flavors: _strings(entry['flavors']),
              platforms: _strings(entry['platforms']),
              transformers: _parseTransformers(entry['transformers'], path),
            ),
    ];
  }

  static List<PubspecAssetTransformer> _parseTransformers(
    Object? node,
    String path,
  ) {
    if (node == null) return const [];
    final context = 'pubspec.yaml: transformers for "$path"';
    if (node is! YamlList) {
      throw FlutterBuildError('$context must be a list');
    }
    final transformers = <PubspecAssetTransformer>[];
    for (final entry in node) {
      if (entry is! YamlMap) {
        throw FlutterBuildError('$context: expected a map');
      }
      final package = entry['package'];
      if (package is! String || package.isEmpty) {
        throw FlutterBuildError('$context: package must be a nonempty string');
      }
      final args = entry['args'] ?? const <String>[];
      if (args is! List || args.any((arg) => arg is! String)) {
        throw FlutterBuildError(
          '$context: args for "$package" must be a list of strings',
        );
      }
      transformers.add(
        PubspecAssetTransformer(package: package, args: args.cast<String>()),
      );
    }
    return transformers;
  }

  static Set<String> _strings(Object? node) => {
    if (node is YamlList)
      for (final value in node)
        if (value is String) value,
  };

  static List<PubspecFontFamily> _parseFonts(Object? node) {
    if (node is! YamlList) return const [];
    return [
      for (final entry in node)
        if (entry is YamlMap)
          if (_valueOf<String>(entry['family']) case final family?)
            if (_parseFontAssets(entry['fonts']) case final fonts
                when fonts.isNotEmpty)
              PubspecFontFamily(family: family, fonts: fonts),
    ];
  }

  static List<PubspecFontAsset> _parseFontAssets(Object? node) {
    if (node is! YamlList) return const [];
    return [
      for (final font in node)
        if (font is YamlMap)
          if (_valueOf<String>(font['asset']) case final asset?)
            PubspecFontAsset(
              asset: asset,
              weight: _valueOf<int>(font['weight']),
              style: _valueOf<String>(font['style']),
            ),
    ];
  }

  /// YAML nodes are dynamically typed; keep the "right type or absent" checks
  /// in one place instead of repeating `is T ? as T : null`.
  static T? _valueOf<T>(Object? node) => node is T ? node : null;
}
