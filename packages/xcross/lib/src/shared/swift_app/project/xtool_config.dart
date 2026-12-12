// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:yaml/yaml.dart';

/// Parsed and validated `xtool.yml` configuration (schema v1).
///
/// Kept strictly separate from `xcross_project.yaml` (`ProjectSettings`) so
/// xcross's own per-project state (such as `bundle_id: original|prefixed`)
/// never collides with `xtool.yml`'s `bundleID` schema.
@internal
@immutable
final class XtoolConfig {
  const XtoolConfig({
    required this.version,
    this.orgID,
    this.bundleID,
    this.product,
    this.project,
    this.scheme,
    this.infoPath,
    this.entitlementsPath,
    this.iconPath,
    this.resources = const [],
    this.skipLSP = false,
    this.extensions = const [],
  });

  /// Parses and validates `xtool.yml` from [content].
  ///
  /// Throws [XcrossError] on invalid YAML, unsupported schema version,
  /// unexpected types, unknown keys (unless [strictUnknownKeys] is `false`, in
  /// which case [warn] receives a message), or invalid field values.
  factory XtoolConfig.parse(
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
    if (document is! YamlMap) {
      throw XcrossError('$sourcePath: root must be a YAML mapping.');
    }

    final root = _stringKeyedMap(document, sourcePath: sourcePath, path: r'$');
    _checkKeys(
      root,
      _rootKeys,
      sourcePath: sourcePath,
      location: 'root',
      strict: strictUnknownKeys,
      warn: warn,
    );

    final rawVersion = root['version'];
    if (rawVersion == null) {
      throw XcrossError(
        '$sourcePath: missing required "version" field (expected '
        '$supportedVersion).',
      );
    }
    if (rawVersion is! int) {
      throw XcrossError(
        '$sourcePath: "version" must be an integer (expected '
        '$supportedVersion, got ${rawVersion.runtimeType}).',
      );
    }
    if (rawVersion != supportedVersion) {
      throw XcrossError(
        '$sourcePath: unsupported version $rawVersion (only version: '
        '$supportedVersion is supported).',
      );
    }

    final iconPath = _optionalRelativePath(
      root['iconPath'],
      sourcePath: sourcePath,
      field: 'iconPath',
    );
    if (iconPath != null && !iconPath.toLowerCase().endsWith('.png')) {
      throw XcrossError(
        '$sourcePath: "iconPath" must end in .png (got "$iconPath").',
      );
    }

    final skipLspRaw = root['skipLSP'];
    final bool skipLSP;
    if (skipLspRaw == null) {
      skipLSP = false;
    } else if (skipLspRaw is bool) {
      skipLSP = skipLspRaw;
    } else {
      throw XcrossError('$sourcePath: "skipLSP" must be a boolean.');
    }

    final extensions = _parseExtensions(
      root['extensions'],
      sourcePath: sourcePath,
      strictUnknownKeys: strictUnknownKeys,
      warn: warn,
    );

    return XtoolConfig(
      version: rawVersion,
      orgID: _optionalString(
        root['orgID'],
        sourcePath: sourcePath,
        field: 'orgID',
      ),
      bundleID: _optionalString(
        root['bundleID'],
        sourcePath: sourcePath,
        field: 'bundleID',
      ),
      product: _optionalProductName(
        root['product'],
        sourcePath: sourcePath,
        field: 'product',
      ),
      project: _optionalRelativePath(
        root['project'],
        sourcePath: sourcePath,
        field: 'project',
        allowRootDot: true,
      ),
      scheme: _optionalString(
        root['scheme'],
        sourcePath: sourcePath,
        field: 'scheme',
      ),
      infoPath: _optionalRelativePath(
        root['infoPath'],
        sourcePath: sourcePath,
        field: 'infoPath',
      ),
      entitlementsPath: _optionalRelativePath(
        root['entitlementsPath'],
        sourcePath: sourcePath,
        field: 'entitlementsPath',
      ),
      iconPath: iconPath,
      resources: _optionalRelativePathList(
        root['resources'],
        sourcePath: sourcePath,
        field: 'resources',
      ),
      skipLSP: skipLSP,
      extensions: extensions,
    );
  }

  /// Canonical file name for xtool project configuration.
  static const String fileName = 'xtool.yml';

  /// Only v1 of the `xtool.yml` schema is supported.
  static const int supportedVersion = 1;

  static const Set<String> _rootKeys = {
    'version',
    'orgID',
    'bundleID',
    'product',
    'project',
    'scheme',
    'infoPath',
    'entitlementsPath',
    'iconPath',
    'resources',
    'skipLSP',
    'extensions',
  };

  static const Set<String> _extensionKeys = {
    'product',
    'bundleID',
    'infoPath',
    'resources',
    'entitlementsPath',
  };

  final int version;
  final String? orgID;
  final String? bundleID;
  final String? product;
  final String? project;
  final String? scheme;
  final String? infoPath;
  final String? entitlementsPath;
  final String? iconPath;
  final List<String> resources;
  final bool skipLSP;
  final List<XtoolExtensionConfig> extensions;

  /// Resolves the app bundle identifier for [productName].
  ///
  /// Uses [bundleID] if set, otherwise `<orgID>.<productName>`. Throws
  /// [XcrossError] when neither [bundleID] nor [orgID] is configured.
  String resolveBundleId(String productName) {
    final resolved = tryResolveBundleId(productName);
    if (resolved != null) return resolved;
    throw XcrossError(
      'Cannot resolve bundle identifier for "$productName": set "bundleID" or '
      '"orgID" in $fileName.',
    );
  }

  /// Resolves the app bundle identifier if [bundleID] or [orgID] is set, or
  /// returns `null` when neither is configured (for example on an Xcode
  /// project whose `PRODUCT_BUNDLE_IDENTIFIER` comes from `project.pbxproj`).
  String? tryResolveBundleId(String productName) {
    if (bundleID != null) return bundleID;
    if (orgID != null) {
      if (productName.trim().isEmpty) return null;
      return '$orgID.$productName';
    }
    return null;
  }

  static List<XtoolExtensionConfig> _parseExtensions(
    Object? raw, {
    required String sourcePath,
    required bool strictUnknownKeys,
    void Function(String message)? warn,
  }) {
    if (raw == null) return const [];
    if (raw is! YamlList) {
      throw XcrossError('$sourcePath: "extensions" must be a list.');
    }
    final seenProducts = <String>{};
    final result = <XtoolExtensionConfig>[];
    for (var i = 0; i < raw.length; i++) {
      final entry = raw[i];
      final fieldPrefix = 'extensions[$i]';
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
        map['infoPath'],
        sourcePath: sourcePath,
        field: '$fieldPrefix.infoPath',
      );
      result.add(
        XtoolExtensionConfig(
          product: product,
          bundleID: _optionalString(
            map['bundleID'],
            sourcePath: sourcePath,
            field: '$fieldPrefix.bundleID',
          ),
          infoPath: infoPath,
          resources: _optionalRelativePathList(
            map['resources'],
            sourcePath: sourcePath,
            field: '$fieldPrefix.resources',
          ),
          entitlementsPath: _optionalRelativePath(
            map['entitlementsPath'],
            sourcePath: sourcePath,
            field: '$fieldPrefix.entitlementsPath',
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
      final suggestion = _caseInsensitiveMatch(key, allowed);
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

  static String? _caseInsensitiveMatch(String key, Set<String> allowed) {
    final lower = key.toLowerCase();
    for (final candidate in allowed) {
      if (candidate.toLowerCase() == lower) return candidate;
    }
    return null;
  }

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

/// One app extension entry in `xtool.yml` `extensions:`.
@internal
@immutable
final class XtoolExtensionConfig {
  const XtoolExtensionConfig({
    required this.product,
    required this.infoPath,
    this.bundleID,
    this.resources = const [],
    this.entitlementsPath,
  });

  final String product;
  final String? bundleID;
  final String infoPath;
  final List<String> resources;
  final String? entitlementsPath;

  /// Resolves the extension's bundle identifier from [bundleID] or
  /// `<appBundleId>.<product>`.
  String resolveBundleId(String appBundleId) {
    if (bundleID != null) return bundleID!;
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

/// Reads and validates `xtool.yml` from an injected [HostFileSystemInterface].
@internal
final class XtoolConfigReader {
  const XtoolConfigReader(
    this.fileSystem,
    this.paths, {
    this.strictUnknownKeys = true,
    this.warn,
  });

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final bool strictUnknownKeys;
  final void Function(String message)? warn;

  /// Path to `xtool.yml` under [projectRoot].
  String configPath(String projectRoot) =>
      paths.join(projectRoot, XtoolConfig.fileName);

  /// Whether `xtool.yml` exists in [projectRoot].
  bool exists(String projectRoot) =>
      fileSystem.file(configPath(projectRoot)).existsSync();

  /// Loads `xtool.yml` from [projectRoot], or returns `null` when absent.
  XtoolConfig? loadIfExists(String projectRoot) {
    final path = configPath(projectRoot);
    final file = fileSystem.file(path);
    if (!file.existsSync()) return null;
    return XtoolConfig.parse(
      file.readAsStringSync(),
      sourcePath: path,
      strictUnknownKeys: strictUnknownKeys,
      warn: warn,
    );
  }

  /// Loads `xtool.yml` from [projectRoot], throwing [XcrossError] if missing.
  XtoolConfig load(String projectRoot) => loadFile(configPath(projectRoot));

  /// Loads and validates `xtool.yml` from [path].
  XtoolConfig loadFile(String path) {
    final file = fileSystem.file(path);
    if (!file.existsSync()) {
      throw XcrossError('Configuration file not found: $path');
    }
    return XtoolConfig.parse(
      file.readAsStringSync(),
      sourcePath: path,
      strictUnknownKeys: strictUnknownKeys,
      warn: warn,
    );
  }
}
