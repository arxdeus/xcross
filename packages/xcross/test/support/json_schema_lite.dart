// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

/// Minimal JSON Schema validator covering the keywords used by repository
/// contract schemas: `$ref` (local `#/$defs/...`), `oneOf`, `type` (string or
/// list), `const`, `enum`, `required`, `properties`,
/// `additionalProperties: false`, `items`, `pattern`, `minimum`, and `maximum`.
/// Returns human-readable violations.
final class JsonSchemaLite {
  JsonSchemaLite(this.schema);

  /// Loads a schema from [file].
  factory JsonSchemaLite.fromFile(File file) => JsonSchemaLite(
    jsonDecode(file.readAsStringSync()) as Map<String, Object?>,
  );

  /// Loads a schema located at [relativePath] inside [package] (default
  /// `xcross`), resolved via `Isolate.resolvePackageUriSync` so it works from
  /// any working directory.
  factory JsonSchemaLite.fromPackagePath(
    String relativePath, {
    String package = 'xcross',
  }) {
    final packageLib = Isolate.resolvePackageUriSync(
      Uri.parse('package:$package/'),
    )!;
    final packageRoot = Directory.fromUri(packageLib).parent;
    final file = File.fromUri(packageRoot.uri.resolve(relativePath));
    return JsonSchemaLite.fromFile(file);
  }

  /// Loads a schema resolved from a `package:` [uri].
  factory JsonSchemaLite.fromPackageUri(Uri uri) {
    final resolved = Isolate.resolvePackageUriSync(uri);
    if (resolved == null) {
      throw ArgumentError.value(uri, 'uri', 'Could not resolve package URI');
    }
    return JsonSchemaLite.fromFile(File.fromUri(resolved));
  }

  /// Loads the published inspect schema from the repository.
  factory JsonSchemaLite.inspectContract() =>
      JsonSchemaLite.fromPackagePath('test/shared/inspect/inspect.schema.json');

  final Map<String, Object?> schema;

  List<String> validate(Object? value) {
    final errors = <String>[];
    _check(schema, value, r'$', errors);
    return errors;
  }

  /// Validates [value] against `#/$defs/<name>` for detailed messages.
  List<String> validateDefinition(String name, Object? value) {
    final errors = <String>[];
    _check({r'$ref': '#/\$defs/$name'}, value, r'$', errors);
    return errors;
  }

  Map<String, Object?> _resolve(Map<String, Object?> node) {
    final ref = node[r'$ref'];
    if (ref is! String) return node;
    Object? target = schema;
    for (final part in ref.substring(2).split('/')) {
      target = (target! as Map<String, Object?>)[part];
    }
    return _resolve(target! as Map<String, Object?>);
  }

  void _check(
    Map<String, Object?> raw,
    Object? value,
    String path,
    List<String> errors,
  ) {
    final node = _resolve(raw);
    final oneOf = node['oneOf'];
    if (oneOf is List) {
      final matches = oneOf.where((option) {
        final optionErrors = <String>[];
        _check(option as Map<String, Object?>, value, path, optionErrors);
        return optionErrors.isEmpty;
      }).length;
      if (matches != 1) {
        errors.add('$path: matches $matches oneOf options (want 1)');
      }
      return;
    }
    if (node.containsKey('const') && node['const'] != value) {
      errors.add('$path: expected const ${node['const']}, got $value');
    }
    final enumValues = node['enum'];
    if (enumValues is List && !enumValues.contains(value)) {
      errors.add('$path: $value not in $enumValues');
    }
    final type = node['type'];
    if (type != null) {
      final types = type is List ? type.cast<String>() : [type as String];
      if (!types.any((t) => _isType(t, value))) {
        errors.add('$path: $value is not of type $types');
        return;
      }
    }
    if (value is String) {
      final pattern = node['pattern'];
      if (pattern is String && !RegExp(pattern).hasMatch(value)) {
        errors.add('$path: "$value" does not match $pattern');
      }
    }
    if (value is num) {
      final minimum = node['minimum'];
      if (minimum is num && value < minimum) {
        errors.add('$path: $value < $minimum');
      }
      final maximum = node['maximum'];
      if (maximum is num && value > maximum) {
        errors.add('$path: $value > $maximum');
      }
    }
    if (value is Map) {
      final required = node['required'];
      if (required is List) {
        for (final key in required) {
          if (!value.containsKey(key)) errors.add('$path: missing "$key"');
        }
      }
      final properties = node['properties'];
      final props = properties is Map ? properties : const <Object?, Object?>{};
      for (final MapEntry(:key, value: child) in value.entries) {
        final childSchema = props[key];
        if (childSchema is Map<String, Object?>) {
          _check(childSchema, child, '$path.$key', errors);
        } else if (node['additionalProperties'] == false) {
          errors.add('$path: unexpected property "$key"');
        }
      }
    }
    if (value is List) {
      final items = node['items'];
      if (items is Map<String, Object?>) {
        for (var i = 0; i < value.length; i++) {
          _check(items, value[i], '$path[$i]', errors);
        }
      }
    }
  }

  static bool _isType(String type, Object? value) => switch (type) {
    'null' => value == null,
    'boolean' => value is bool,
    'integer' => value is int,
    'number' => value is num,
    'string' => value is String,
    'array' => value is List,
    'object' => value is Map,
    _ => false,
  };
}
