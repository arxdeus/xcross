// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/config/project_settings.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:yaml/yaml.dart';

/// Parsed and validated `swift:` section inside `xcross_project.yaml`.
///
/// Coexists with top-level [ProjectSettings] keys (such as
/// `bundle_id: original|prefixed`, `ios_app_dir`, and `roots:`).
@internal
@immutable
final class SwiftProjectConfig {
  const SwiftProjectConfig({
    this.orgId,
    this.bundleId,
    this.product,
    this.project,
    this.scheme,
    this.infoPath,
    this.entitlementsPath,
    this.iconPath,
    this.resources = const [],
    this.skipLsp = false,
    this.extensions = const [],
  });

  /// Parses and validates the `swift:` section in [content], throwing
  /// [XcrossError] when the section is missing or invalid.
  factory SwiftProjectConfig.parse(
    String content, {
    String sourcePath = fileName,
    bool strictUnknownKeys = true,
    void Function(String message)? warn,
  }) {
    final parsed = tryParse(
      content,
      sourcePath: sourcePath,
      strictUnknownKeys: strictUnknownKeys,
      warn: warn,
    );
    if (parsed == null) {
      throw XcrossError('$sourcePath: missing "$sectionName" section.');
    }
    return parsed;
  }

  /// Canonical file name for xcross project configuration.
  static const String fileName = ProjectSettings.projectFileName;

  /// Top-level YAML section name storing Swift/Xcode app configuration.
  static const String sectionName = 'swift';

  static const Set<String> _swiftKeys = {
    'org_id',
    'bundle_id',
    'product',
    'project',
    'scheme',
    'info_path',
    'entitlements_path',
    'icon_path',
    'resources',
    'skip_lsp',
    'extensions',
  };

  static const Set<String> _extensionKeys = {
    'product',
    'bundle_id',
    'info_path',
    'resources',
    'entitlements_path',
  };

  /// Parses the optional `swift:` section of `xcross_project.yaml` from
  /// [content].
  ///
  /// Returns `null` when [content] is empty or omits the `swift:` section.
  /// Throws [XcrossError] on invalid YAML, non-mapping root or `swift:` value,
  /// unknown keys under `swift:` (unless [strictUnknownKeys] is `false`, in
  /// which case [warn] receives a message), or invalid field values.
  static SwiftProjectConfig? tryParse(
    String content, {
    String sourcePath = fileName,
    bool strictUnknownKeys = true,
    void Function(String message)? warn,
  }) {
    final Object? document;
    try {
      document = loadYaml(content);
    } on YamlException catch (error) {
      throw XcrossError('$sourcePath: invalid YAML: ${error.message}');
    }
    if (document == null) return null;
    if (document is! YamlMap) {
      throw XcrossError('$sourcePath: root must be a YAML mapping.');
    }

    final rawSwift = document[sectionName];
    if (rawSwift == null) return null;
    if (rawSwift is! YamlMap) {
      throw XcrossError('$sourcePath: "$sectionName" must be a YAML mapping.');
    }

    final root = _stringKeyedMap(
      rawSwift,
      sourcePath: sourcePath,
      path: r'$.swift',
    );
    _checkKeys(
      root,
      _swiftKeys,
      sourcePath: sourcePath,
      location: sectionName,
      strict: strictUnknownKeys,
      warn: warn,
    );

    final iconPath = _optionalRelativePath(
      root['icon_path'],
      sourcePath: sourcePath,
      field: '$sectionName.icon_path',
    );
    if (iconPath != null && !iconPath.toLowerCase().endsWith('.png')) {
      throw XcrossError(
        '$sourcePath: "$sectionName.icon_path" must end in .png '
        '(got "$iconPath").',
      );
    }

    final skipLspRaw = root['skip_lsp'];
    final bool skipLsp;
    if (skipLspRaw == null) {
      skipLsp = false;
    } else if (skipLspRaw is bool) {
      skipLsp = skipLspRaw;
    } else {
      throw XcrossError(
        '$sourcePath: "$sectionName.skip_lsp" must be a boolean.',
      );
    }

    final extensions = _parseExtensions(
      root['extensions'],
      sourcePath: sourcePath,
      strictUnknownKeys: strictUnknownKeys,
      warn: warn,
    );

    return SwiftProjectConfig(
      orgId: _optionalString(
        root['org_id'],
        sourcePath: sourcePath,
        field: '$sectionName.org_id',
      ),
      bundleId: _optionalString(
        root['bundle_id'],
        sourcePath: sourcePath,
        field: '$sectionName.bundle_id',
      ),
      product: _optionalProductName(
        root['product'],
        sourcePath: sourcePath,
        field: '$sectionName.product',
      ),
      project: _optionalRelativePath(
        root['project'],
        sourcePath: sourcePath,
        field: '$sectionName.project',
        allowRootDot: true,
      ),
      scheme: _optionalString(
        root['scheme'],
        sourcePath: sourcePath,
        field: '$sectionName.scheme',
      ),
      infoPath: _optionalRelativePath(
        root['info_path'],
        sourcePath: sourcePath,
        field: '$sectionName.info_path',
      ),
      entitlementsPath: _optionalRelativePath(
        root['entitlements_path'],
        sourcePath: sourcePath,
        field: '$sectionName.entitlements_path',
      ),
      iconPath: iconPath,
      resources: _optionalRelativePathList(
        root['resources'],
        sourcePath: sourcePath,
        field: '$sectionName.resources',
      ),
      skipLsp: skipLsp,
      extensions: extensions,
    );
  }

  final String? orgId;
  final String? bundleId;
  final String? product;
  final String? project;
  final String? scheme;
  final String? infoPath;
  final String? entitlementsPath;
  final String? iconPath;
  final List<String> resources;
  final bool skipLsp;
  final List<SwiftExtensionConfig> extensions;

  /// Resolves the app bundle identifier for [productName].
  ///
  /// Uses [bundleId] if set, otherwise `<orgId>.<productName>`. Throws
  /// [XcrossError] when neither [bundleId] nor [orgId] is configured.
  String resolveBundleId(String productName) {
    final resolved = tryResolveBundleId(productName);
    if (resolved != null) return resolved;
    throw XcrossError(
      'Cannot resolve bundle identifier for "$productName": set '
      '"$sectionName.bundle_id" or "$sectionName.org_id" in $fileName.',
    );
  }

  /// Resolves the app bundle identifier if [bundleId] or [orgId] is set, or
  /// returns `null` when neither is configured (for example on an Xcode
  /// project whose `PRODUCT_BUNDLE_IDENTIFIER` comes from `project.pbxproj`).
  String? tryResolveBundleId(String productName) {
    if (bundleId != null) return bundleId;
    if (orgId != null) {
      if (productName.trim().isEmpty) return null;
      return '$orgId.$productName';
    }
    return null;
  }

  static List<SwiftExtensionConfig> _parseExtensions(
    Object? raw, {
    required String sourcePath,
    required bool strictUnknownKeys,
    void Function(String message)? warn,
  }) {
    if (raw == null) return const [];
    if (raw is! YamlList) {
      throw XcrossError(
        '$sourcePath: "$sectionName.extensions" must be a list.',
      );
    }
    final seenProducts = <String>{};
    final result = <SwiftExtensionConfig>[];
    for (var i = 0; i < raw.length; i++) {
      final entry = raw[i];
      final fieldPrefix = '$sectionName.extensions[$i]';
      if (entry is! YamlMap) {
        throw XcrossError(
          '$sourcePath: "$fieldPrefix" must be a YAML mapping.',
        );
      }
      final map = _stringKeyedMap(
        entry,
        sourcePath: sourcePath,
        path: fieldPrefix,
      );
      _checkKeys(
        map,
        _extensionKeys,
        sourcePath: sourcePath,
        location: fieldPrefix,
        strict: strictUnknownKeys,
        warn: warn,
      );
      final product = _requiredProductName(
        map['product'],
        sourcePath: sourcePath,
        field: '$fieldPrefix.product',
      );
      if (!seenProducts.add(product)) {
        throw XcrossError(
          '$sourcePath: duplicate extension product "$product" at '
          '$fieldPrefix.',
        );
      }
      final infoPath = _requiredRelativePath(
        map['info_path'],
        sourcePath: sourcePath,
        field: '$fieldPrefix.info_path',
      );
      result.add(
        SwiftExtensionConfig(
          product: product,
          infoPath: infoPath,
          bundleId: _optionalString(
            map['bundle_id'],
            sourcePath: sourcePath,
            field: '$fieldPrefix.bundle_id',
          ),
          resources: _optionalRelativePathList(
            map['resources'],
            sourcePath: sourcePath,
            field: '$fieldPrefix.resources',
          ),
          entitlementsPath: _optionalRelativePath(
            map['entitlements_path'],
            sourcePath: sourcePath,
            field: '$fieldPrefix.entitlements_path',
          ),
        ),
      );
    }
    return List.unmodifiable(result);
  }

  static Map<String, Object?> _stringKeyedMap(
    YamlMap map, {
    required String sourcePath,
    required String path,
  }) {
    final result = <String, Object?>{};
    for (final entry in map.entries) {
      final key = entry.key;
      if (key is! String) {
        throw XcrossError(
          '$sourcePath: all mapping keys at $path must be strings '
          '(got ${key.runtimeType}).',
        );
      }
      result[key] = entry.value;
    }
    return result;
  }

  static void _checkKeys(
    Map<String, Object?> map,
    Set<String> allowed, {
    required String sourcePath,
    required String location,
    required bool strict,
    void Function(String message)? warn,
  }) {
    for (final key in map.keys) {
      if (allowed.contains(key)) continue;
      final suggestion = _suggestKey(key, allowed);
      final hint = suggestion == null ? '' : ' (did you mean "$suggestion"?)';
      final message =
          '$sourcePath: unknown key "$key" in $location$hint. '
          'Allowed keys: ${(allowed.toList()..sort()).join(', ')}.';
      if (strict) {
        throw XcrossError(message);
      }
      warn?.call(message);
    }
  }

  static String? _suggestKey(String key, Set<String> allowed) {
    final normalized = _normalizeKeyForHint(key);
    for (final candidate in allowed) {
      if (_normalizeKeyForHint(candidate) == normalized) return candidate;
    }
    return null;
  }

  static String _normalizeKeyForHint(String key) =>
      key.toLowerCase().replaceAll(RegExp('[_-]'), '');

  static String _requiredString(
    Object? raw, {
    required String sourcePath,
    required String field,
  }) {
    if (raw == null) {
      throw XcrossError('$sourcePath: "$field" is required.');
    }
    if (raw is! String) {
      throw XcrossError('$sourcePath: "$field" must be a string.');
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw XcrossError('$sourcePath: "$field" must not be empty.');
    }
    return trimmed;
  }

  static String? _optionalString(
    Object? raw, {
    required String sourcePath,
    required String field,
  }) {
    if (raw == null) return null;
    if (raw is! String) {
      throw XcrossError('$sourcePath: "$field" must be a string.');
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw XcrossError('$sourcePath: "$field" must not be empty.');
    }
    return trimmed;
  }

  static List<String> _optionalRelativePathList(
    Object? raw, {
    required String sourcePath,
    required String field,
  }) {
    if (raw == null) return const [];
    if (raw is! YamlList) {
      throw XcrossError('$sourcePath: "$field" must be a list of strings.');
    }
    final items = <String>[];
    for (var i = 0; i < raw.length; i++) {
      items.add(
        _requiredRelativePath(
          raw[i],
          sourcePath: sourcePath,
          field: '$field[$i]',
        ),
      );
    }
    return List.unmodifiable(items);
  }

  static String _requiredRelativePath(
    Object? raw, {
    required String sourcePath,
    required String field,
    bool allowRootDot = false,
  }) {
    final value = _requiredString(raw, sourcePath: sourcePath, field: field);
    return _validateRelativePath(
      value,
      sourcePath: sourcePath,
      field: field,
      allowRootDot: allowRootDot,
    );
  }

  static String? _optionalRelativePath(
    Object? raw, {
    required String sourcePath,
    required String field,
    bool allowRootDot = false,
  }) {
    final value = _optionalString(raw, sourcePath: sourcePath, field: field);
    if (value == null) return null;
    return _validateRelativePath(
      value,
      sourcePath: sourcePath,
      field: field,
      allowRootDot: allowRootDot,
    );
  }

  static String _validateRelativePath(
    String value, {
    required String sourcePath,
    required String field,
    bool allowRootDot = false,
  }) {
    if (value.contains('\x00') ||
        value.contains('\r') ||
        value.contains('\n')) {
      throw XcrossError(
        '$sourcePath: "$field" contains invalid control characters.',
      );
    }
    if (value.startsWith('/') ||
        value.startsWith(r'\') ||
        RegExp('^[A-Za-z]:').hasMatch(value)) {
      throw XcrossError(
        '$sourcePath: "$field" must be a relative path inside the project '
        'root (got "$value").',
      );
    }
    var depth = 0;
    for (final segment in value.split(RegExp(r'[/\\]'))) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (depth == 0) {
          throw XcrossError(
            '$sourcePath: "$field" must stay inside the project root '
            '(got "$value").',
          );
        }
        depth--;
      } else {
        depth++;
      }
    }
    if (!allowRootDot && depth == 0) {
      throw XcrossError(
        '$sourcePath: "$field" must reference a path inside the project root '
        '(got "$value").',
      );
    }
    return value;
  }

  static String _requiredProductName(
    Object? raw, {
    required String sourcePath,
    required String field,
  }) => _validateProductName(
    _requiredString(raw, sourcePath: sourcePath, field: field),
    sourcePath: sourcePath,
    field: field,
  );

  static String? _optionalProductName(
    Object? raw, {
    required String sourcePath,
    required String field,
  }) {
    final value = _optionalString(raw, sourcePath: sourcePath, field: field);
    if (value == null) return null;
    return _validateProductName(value, sourcePath: sourcePath, field: field);
  }

  static String _validateProductName(
    String value, {
    required String sourcePath,
    required String field,
  }) {
    if (value == '.' ||
        value.contains('..') ||
        value.contains('/') ||
        value.contains(r'\') ||
        value.contains(':') ||
        value.contains('\x00') ||
        value.contains('\r') ||
        value.contains('\n')) {
      throw XcrossError(
        '$sourcePath: "$field" must be a single path-safe name (got "$value").',
      );
    }
    return value;
  }
}

/// One app extension entry in `xcross_project.yaml` `swift.extensions:`.
@internal
@immutable
final class SwiftExtensionConfig {
  const SwiftExtensionConfig({
    required this.product,
    required this.infoPath,
    this.bundleId,
    this.resources = const [],
    this.entitlementsPath,
  });

  final String product;
  final String infoPath;
  final String? bundleId;
  final List<String> resources;
  final String? entitlementsPath;

  /// Resolves the extension's bundle identifier from [bundleId] or
  /// `<appBundleId>.<product>`.
  String resolveBundleId(String appBundleId) {
    if (bundleId != null) return bundleId!;
    final trimmedApp = appBundleId.trim();
    if (trimmedApp.isEmpty) {
      throw XcrossError(
        'Cannot resolve bundle identifier for extension "$product": '
        'parent app bundle identifier is empty.',
      );
    }
    return '$trimmedApp.$product';
  }
}

/// Reads and validates the `swift:` section of `xcross_project.yaml` from an
/// injected [HostFileSystemInterface].
@internal
final class SwiftProjectConfigReader {
  const SwiftProjectConfigReader(
    this.fileSystem,
    this.paths, {
    this.strictUnknownKeys = true,
    this.warn,
  });

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final bool strictUnknownKeys;
  final void Function(String message)? warn;

  /// Path to the project settings file under [projectRoot].
  String configPath(String projectRoot) =>
      ProjectSettings(
        fileSystem: fileSystem,
        projectRoot: projectRoot,
        paths: paths,
      ).existingProjectPath ??
      paths.join(projectRoot, SwiftProjectConfig.fileName);

  /// Whether `xcross_project.yaml` in [projectRoot] defines a non-null
  /// `swift:` section.
  bool hasSwiftSection(String projectRoot) {
    final file = fileSystem.file(configPath(projectRoot));
    if (!file.existsSync()) return false;
    final Object? document;
    try {
      document = loadYaml(file.readAsStringSync());
    } on FileSystemException {
      return false;
    } on YamlException {
      return false;
    }
    return document is YamlMap &&
        document.containsKey(SwiftProjectConfig.sectionName) &&
        document[SwiftProjectConfig.sectionName] != null;
  }

  /// Loads `swift:` from `xcross_project.yaml` in [projectRoot], or returns
  /// `null` when the file or `swift:` section is absent.
  SwiftProjectConfig? loadIfExists(String projectRoot) {
    final path = configPath(projectRoot);
    final file = fileSystem.file(path);
    if (!file.existsSync()) return null;
    return SwiftProjectConfig.tryParse(
      file.readAsStringSync(),
      sourcePath: path,
      strictUnknownKeys: strictUnknownKeys,
      warn: warn,
    );
  }

  /// Loads `swift:` from `xcross_project.yaml` in [projectRoot], throwing
  /// [XcrossError] if the file or section is missing.
  SwiftProjectConfig load(String projectRoot) =>
      loadFile(configPath(projectRoot));

  /// Loads and validates `swift:` from [path].
  SwiftProjectConfig loadFile(String path) {
    final file = fileSystem.file(path);
    if (!file.existsSync()) {
      throw XcrossError('Configuration file not found: $path');
    }
    return SwiftProjectConfig.parse(
      file.readAsStringSync(),
      sourcePath: path,
      strictUnknownKeys: strictUnknownKeys,
      warn: warn,
    );
  }
}
