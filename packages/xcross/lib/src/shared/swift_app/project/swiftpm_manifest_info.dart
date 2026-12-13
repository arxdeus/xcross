// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swiftpm/host_policy.dart';
import 'package:xcross/src/shared/swiftpm/manifest_lexer.dart';

/// Kind of buildable product declared in a SwiftPM package.
@internal
enum SwiftPmProductKind { library, executable }

/// Linkage kind of a SwiftPM `.library` product.
@internal
enum SwiftPmLibraryKind { automatic, dynamic, static }

/// Target type declared in a SwiftPM package.
@internal
enum SwiftPmTargetType {
  regular,
  executable,
  test,
  macro,
  plugin,
  binary,
  system,
}

/// Dependency entry kind on a SwiftPM target.
@internal
enum SwiftPmTargetDependencyKind { byName, target, product }

/// Resource handling rule on a SwiftPM target.
@internal
enum SwiftPmResourceRule { process, copy, embedInCode }

/// One buildable product in a [SwiftPmManifestInfo].
@internal
@immutable
final class SwiftPmProductInfo {
  const SwiftPmProductInfo({
    required this.name,
    required this.kind,
    this.libraryKind,
    this.targets = const [],
  });

  final String name;
  final SwiftPmProductKind kind;
  final SwiftPmLibraryKind? libraryKind;
  final List<String> targets;
}

/// One dependency reference declared by a SwiftPM target.
@internal
@immutable
final class SwiftPmTargetDependencyInfo {
  const SwiftPmTargetDependencyInfo({
    required this.kind,
    required this.name,
    this.package,
  });

  final SwiftPmTargetDependencyKind kind;
  final String name;
  final String? package;
}

/// One resource entry declared by a SwiftPM target.
@internal
@immutable
final class SwiftPmResourceInfo {
  const SwiftPmResourceInfo({
    required this.path,
    required this.rule,
    this.localization,
  });

  final String path;
  final SwiftPmResourceRule rule;
  final String? localization;
}

/// One target declared in a [SwiftPmManifestInfo].
@internal
@immutable
final class SwiftPmTargetInfo {
  const SwiftPmTargetInfo({
    required this.name,
    required this.type,
    this.path,
    this.resources = const [],
    this.dependencies = const [],
  });

  final String name;
  final SwiftPmTargetType type;
  final String? path;
  final List<SwiftPmResourceInfo> resources;
  final List<SwiftPmTargetDependencyInfo> dependencies;
}

/// Pure-text fallback parser for `Package.swift` when `swift package
/// dump-package` is unavailable or slow (for example in `doctor` and
/// `inspect project` checks).
@internal
SwiftPmManifestInfo parseManifestFallback(String packageSwiftText) =>
    SwiftPmManifestInfo.parseManifestFallback(packageSwiftText);

/// Strongly typed SwiftPM package manifest metadata from `swift package
/// dump-package` or [parseManifestFallback].
@internal
@immutable
final class SwiftPmManifestInfo {
  const SwiftPmManifestInfo({
    required this.name,
    this.iosDeploymentTarget,
    this.products = const [],
    this.targets = const [],
  });

  /// Parses the JSON output produced by `swift package dump-package`.
  factory SwiftPmManifestInfo.fromDumpPackageJson(String jsonText) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonText);
    } on FormatException catch (error) {
      throw XcrossError(
        'Invalid swift package dump-package JSON: ${error.message}',
      );
    }
    if (decoded is! Map<Object?, Object?>) {
      throw XcrossError(
        'Invalid swift package dump-package JSON: expected a JSON object.',
      );
    }
    return SwiftPmManifestInfo.fromJson(decoded);
  }

  /// Parses a decoded JSON map from `swift package dump-package`.
  factory SwiftPmManifestInfo.fromJson(Map<Object?, Object?> json) {
    final rawName = json['name'];
    if (rawName is! String || rawName.trim().isEmpty) {
      throw XcrossError(
        'Invalid swift package dump-package JSON: missing package "name".',
      );
    }

    final iosDeploymentTarget = _parseIosDeploymentTarget(json['platforms']);
    final products = _parseProducts(json['products']);
    final targets = _parseTargets(json['targets']);

    return SwiftPmManifestInfo(
      name: rawName.trim(),
      iosDeploymentTarget: iosDeploymentTarget,
      products: products,
      targets: targets,
    );
  }

  final String name;
  final String? iosDeploymentTarget;
  final List<SwiftPmProductInfo> products;
  final List<SwiftPmTargetInfo> targets;

  /// All `.library` products declared by the package.
  List<SwiftPmProductInfo> get libraryProducts => List.unmodifiable(
    products.where((product) => product.kind == SwiftPmProductKind.library),
  );

  /// All `.executable` products declared by the package.
  List<SwiftPmProductInfo> get executableProducts => List.unmodifiable(
    products.where((product) => product.kind == SwiftPmProductKind.executable),
  );

  /// All `.executableTarget` targets declared by the package.
  List<SwiftPmTargetInfo> get executableTargets => List.unmodifiable(
    targets.where((target) => target.type == SwiftPmTargetType.executable),
  );

  /// Returns the product named [productName], or `null` if absent.
  SwiftPmProductInfo? productNamed(String productName) {
    for (final product in products) {
      if (product.name == productName) return product;
    }
    return null;
  }

  /// Returns the target named [targetName], or `null` if absent.
  SwiftPmTargetInfo? targetNamed(String targetName) {
    for (final target in targets) {
      if (target.name == targetName) return target;
    }
    return null;
  }

  /// Parses `Package.swift` using pure text scanning.
  ///
  /// Extracts package [name], `.iOS(.vXX)` / `.iOS("XX.Y")` deployment target,
  /// declared `.library` / `.executable` products, and declared targets. Throws
  /// [XcrossError] when the package name cannot be determined.
  static SwiftPmManifestInfo parseManifestFallback(String packageSwiftText) {
    final info = tryParseManifestFallback(packageSwiftText);
    if (info == null) {
      throw XcrossError(
        'Could not parse package name from Package.swift manifest.',
      );
    }
    return info;
  }

  /// Variant of [parseManifestFallback] that returns `null` if [packageSwiftText]
  /// does not contain a statically extractable `Package(name: ...)` declaration.
  static SwiftPmManifestInfo? tryParseManifestFallback(
    String packageSwiftText,
  ) {
    final source = _stripComments(packageSwiftText);
    final code = SwiftPmManifestLexer.swiftCodeMask(source);
    final constants = SwiftPmManifestLexer.manifestStringConstants(source);
    final packageCall = _findTopLevelPackageCall(source, code);
    if (packageCall == null) return null;

    final args = _splitCallArguments(packageCall, code);
    final packageName = _stringValue(args['name'], constants);
    if (packageName == null || packageName.isEmpty) return null;

    final iosVersions = SwiftPmManifestLexer.iosPlatformVersions(source);
    final iosDeploymentTarget = iosVersions.isEmpty ? null : iosVersions.first;

    final productsText = _resolveArrayText(args['products'], source, code);
    final products = productsText != null
        ? _parseProductsFallback(productsText, constants)
        : _parseStandaloneProductsFallback(source, code, constants);

    final targetsText = _resolveArrayText(args['targets'], source, code);
    final targets = targetsText != null
        ? _parseTargetsFallback(targetsText, constants)
        : const <SwiftPmTargetInfo>[];

    return SwiftPmManifestInfo(
      name: packageName,
      iosDeploymentTarget: iosDeploymentTarget,
      products: products,
      targets: targets,
    );
  }

  static String? _parseIosDeploymentTarget(Object? rawPlatforms) {
    if (rawPlatforms is! List<Object?>) return null;
    for (final entry in rawPlatforms) {
      if (entry is! Map<Object?, Object?>) continue;
      final platformName = entry['platformName'];
      if (platformName is! String || platformName.toLowerCase() != 'ios') {
        continue;
      }
      final version = entry['version'];
      if (version is String && version.trim().isNotEmpty) {
        return version.trim();
      }
    }
    return null;
  }

  static List<SwiftPmProductInfo> _parseProducts(Object? rawProducts) {
    if (rawProducts == null) return const [];
    if (rawProducts is! List<Object?>) {
      throw XcrossError(
        'Invalid swift package dump-package JSON: "products" must be a list.',
      );
    }
    final result = <SwiftPmProductInfo>[];
    for (final entry in rawProducts) {
      if (entry is! Map<Object?, Object?>) {
        throw XcrossError(
          'Invalid swift package dump-package JSON: each product must be an '
          'object.',
        );
      }
      final name = entry['name'];
      if (name is! String || name.trim().isEmpty) {
        throw XcrossError(
          'Invalid swift package dump-package JSON: product is missing "name".',
        );
      }
      final typeMap = entry['type'];
      if (typeMap is! Map<Object?, Object?>) {
        throw XcrossError(
          'Invalid swift package dump-package JSON: product "$name" is '
          'missing "type".',
        );
      }

      final SwiftPmProductKind kind;
      SwiftPmLibraryKind? libraryKind;
      if (typeMap.containsKey('library')) {
        kind = SwiftPmProductKind.library;
        libraryKind = _parseLibraryKind(typeMap['library']);
      } else if (typeMap.containsKey('executable')) {
        kind = SwiftPmProductKind.executable;
      } else {
        // Skip non-app/library product kinds such as `.plugin` or `.snippet`.
        continue;
      }

      final targets = _stringList(entry['targets']);
      result.add(
        SwiftPmProductInfo(
          name: name.trim(),
          kind: kind,
          libraryKind: libraryKind,
          targets: targets,
        ),
      );
    }
    return List.unmodifiable(result);
  }

  static SwiftPmLibraryKind? _parseLibraryKind(Object? rawLibrary) {
    if (rawLibrary is! List<Object?> || rawLibrary.isEmpty) return null;
    return switch (rawLibrary.first) {
      'automatic' => SwiftPmLibraryKind.automatic,
      'dynamic' => SwiftPmLibraryKind.dynamic,
      'static' => SwiftPmLibraryKind.static,
      _ => null,
    };
  }

  static List<SwiftPmTargetInfo> _parseTargets(Object? rawTargets) {
    if (rawTargets == null) return const [];
    if (rawTargets is! List<Object?>) {
      throw XcrossError(
        'Invalid swift package dump-package JSON: "targets" must be a list.',
      );
    }
    final result = <SwiftPmTargetInfo>[];
    for (final entry in rawTargets) {
      if (entry is! Map<Object?, Object?>) {
        throw XcrossError(
          'Invalid swift package dump-package JSON: each target must be an '
          'object.',
        );
      }
      final name = entry['name'];
      if (name is! String || name.trim().isEmpty) {
        throw XcrossError(
          'Invalid swift package dump-package JSON: target is missing "name".',
        );
      }
      final type = _parseTargetType(entry['type'], targetName: name);
      final rawPath = entry['path'];
      final path = rawPath is String && rawPath.trim().isNotEmpty
          ? rawPath.trim()
          : null;
      result.add(
        SwiftPmTargetInfo(
          name: name.trim(),
          type: type,
          path: path,
          resources: _parseResources(entry['resources']),
          dependencies: _parseTargetDependencies(entry['dependencies']),
        ),
      );
    }
    return List.unmodifiable(result);
  }

  static SwiftPmTargetType _parseTargetType(
    Object? rawType, {
    required String targetName,
  }) => switch (rawType) {
    'regular' => SwiftPmTargetType.regular,
    'executable' => SwiftPmTargetType.executable,
    'test' => SwiftPmTargetType.test,
    'macro' => SwiftPmTargetType.macro,
    'plugin' => SwiftPmTargetType.plugin,
    'binary' => SwiftPmTargetType.binary,
    'system' => SwiftPmTargetType.system,
    _ => throw XcrossError(
      'Invalid swift package dump-package JSON: unsupported target type '
      '"$rawType" on target "$targetName".',
    ),
  };

  static List<SwiftPmResourceInfo> _parseResources(Object? rawResources) {
    if (rawResources is! List<Object?>) return const [];
    final result = <SwiftPmResourceInfo>[];
    for (final entry in rawResources) {
      if (entry is! Map<Object?, Object?>) continue;
      final path = entry['path'];
      if (path is! String || path.trim().isEmpty) continue;
      final ruleMap = entry['rule'];
      if (ruleMap is! Map<Object?, Object?>) continue;

      final SwiftPmResourceRule rule;
      String? localization;
      if (ruleMap.containsKey('process')) {
        rule = SwiftPmResourceRule.process;
        final processDetails = ruleMap['process'];
        if (processDetails case {'localization': final String loc}) {
          localization = loc;
        }
      } else if (ruleMap.containsKey('copy')) {
        rule = SwiftPmResourceRule.copy;
      } else if (ruleMap.containsKey('embedInCode')) {
        rule = SwiftPmResourceRule.embedInCode;
      } else {
        continue;
      }
      result.add(
        SwiftPmResourceInfo(
          path: path.trim(),
          rule: rule,
          localization: localization,
        ),
      );
    }
    return List.unmodifiable(result);
  }

  static List<SwiftPmTargetDependencyInfo> _parseTargetDependencies(
    Object? rawDependencies,
  ) {
    if (rawDependencies is! List<Object?>) return const [];
    final result = <SwiftPmTargetDependencyInfo>[];
    for (final entry in rawDependencies) {
      if (entry is! Map<Object?, Object?>) continue;
      if (entry['byName'] case final List<Object?> list when list.isNotEmpty) {
        if (list.first case final String depName) {
          result.add(
            SwiftPmTargetDependencyInfo(
              kind: SwiftPmTargetDependencyKind.byName,
              name: depName,
            ),
          );
        }
      } else if (entry['target'] case final List<Object?> list
          when list.isNotEmpty) {
        if (list.first case final String depName) {
          result.add(
            SwiftPmTargetDependencyInfo(
              kind: SwiftPmTargetDependencyKind.target,
              name: depName,
            ),
          );
        }
      } else if (entry['product'] case final List<Object?> list
          when list.length >= 2) {
        final productName = list[0];
        final packageName = list[1];
        if (productName is String && packageName is String) {
          result.add(
            SwiftPmTargetDependencyInfo(
              kind: SwiftPmTargetDependencyKind.product,
              name: productName,
              package: packageName,
            ),
          );
        }
      }
    }
    return List.unmodifiable(result);
  }

  static List<String> _stringList(Object? raw) {
    if (raw is! List<Object?>) return const [];
    return List.unmodifiable([
      for (final item in raw)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ]);
  }

  static String? _findTopLevelPackageCall(String source, List<bool> code) {
    final pattern = RegExp(r'\bPackage\s*\(');
    for (final match in pattern.allMatches(source)) {
      if (!code[match.start]) continue;
      if (match.start > 0 && source[match.start - 1] == '.') continue;
      final open = match.end - 1;
      final close = _indexOfMatchingDelimiter(source, open, code);
      if (close > open) return source.substring(match.start, close + 1);
    }
    return null;
  }

  static int _indexOfMatchingDelimiter(
    String source,
    int openIndex,
    List<bool> code,
  ) {
    final open = source[openIndex];
    final close = switch (open) {
      '(' => ')',
      '[' => ']',
      '{' => '}',
      _ => '',
    };
    if (close.isEmpty) return -1;
    var depth = 0;
    for (var i = openIndex; i < source.length; i++) {
      if (!code[i]) continue;
      final ch = source[i];
      if (ch == open) {
        depth++;
      } else if (ch == close) {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  static String _stripComments(String source) {
    final buffer = StringBuffer();
    var i = 0;
    while (i < source.length) {
      if (source.startsWith('//', i)) {
        final end = source.indexOf('\n', i + 2);
        if (end < 0) break;
        i = end;
        continue;
      }
      if (source.startsWith('/*', i)) {
        var depth = 0;
        do {
          if (source.startsWith('/*', i)) {
            depth++;
            i += 2;
          } else if (source.startsWith('*/', i)) {
            depth--;
            i += 2;
          } else {
            i++;
          }
        } while (i < source.length && depth > 0);
        buffer.write(' ');
        continue;
      }

      var hashes = 0;
      while (i + hashes < source.length && source[i + hashes] == '#') {
        hashes++;
      }
      final quote = i + hashes;
      if (quote < source.length &&
          source[quote] == '"' &&
          (hashes == 0 || quote > i)) {
        final quotes = source.startsWith('"""', quote) ? 3 : 1;
        final delimiter =
            '${quotes == 3 ? '"""' : '"'}${List.filled(hashes, '#').join()}';
        var cursor = quote + quotes;
        while (cursor < source.length) {
          if (source.startsWith(delimiter, cursor)) {
            cursor += delimiter.length;
            break;
          }
          if (hashes == 0 && source[cursor] == r'\') {
            cursor += 2;
          } else {
            cursor++;
          }
        }
        final end = cursor.clamp(0, source.length);
        buffer.write(source.substring(i, end));
        i = end;
        continue;
      }

      buffer.write(source[i]);
      i++;
    }
    return buffer.toString();
  }

  static List<String> _splitTopLevelComma(String inner, List<bool> code) {
    final parts = <String>[];
    var parenDepth = 0;
    var bracketDepth = 0;
    var braceDepth = 0;
    var start = 0;

    for (var i = 0; i < inner.length; i++) {
      if (!code[i]) continue;
      switch (inner[i]) {
        case '(':
          parenDepth++;
        case ')':
          if (parenDepth > 0) parenDepth--;
        case '[':
          bracketDepth++;
        case ']':
          if (bracketDepth > 0) bracketDepth--;
        case '{':
          braceDepth++;
        case '}':
          if (braceDepth > 0) braceDepth--;
        case ',':
          if (parenDepth == 0 && bracketDepth == 0 && braceDepth == 0) {
            final segment = _stripComments(inner.substring(start, i)).trim();
            if (segment.isNotEmpty) parts.add(segment);
            start = i + 1;
          }
      }
    }
    final tail = _stripComments(inner.substring(start)).trim();
    if (tail.isNotEmpty) parts.add(tail);
    return parts;
  }

  static Map<String, String> _splitCallArguments(
    String callText,
    List<bool> fullCode,
  ) {
    final open = callText.indexOf('(');
    if (open < 0) return const {};
    final callCode = fullCode.length == callText.length
        ? fullCode
        : SwiftPmManifestLexer.swiftCodeMask(callText);
    final close = _indexOfMatchingDelimiter(callText, open, callCode);
    if (close <= open) return const {};
    final inner = callText.substring(open + 1, close);
    final code = callCode.sublist(open + 1, close);
    final args = <String, String>{};
    for (final part in _splitTopLevelComma(inner, code)) {
      final cleanedPart = _stripComments(part).trim();
      if (cleanedPart.isEmpty) continue;
      final partCode = SwiftPmManifestLexer.swiftCodeMask(cleanedPart);
      final colonIndex = _firstTopLevelColon(cleanedPart, partCode);
      if (colonIndex <= 0) continue;
      final label = _stripComments(cleanedPart.substring(0, colonIndex)).trim();
      final value = _stripComments(
        cleanedPart.substring(colonIndex + 1),
      ).trim();
      if (label.isNotEmpty && value.isNotEmpty) {
        args[label] = value;
      }
    }
    return args;
  }

  static int _firstTopLevelColon(String text, List<bool> code) {
    var parenDepth = 0;
    var bracketDepth = 0;
    var braceDepth = 0;
    for (var i = 0; i < text.length; i++) {
      if (!code[i]) continue;
      switch (text[i]) {
        case '(':
          parenDepth++;
        case ')':
          if (parenDepth > 0) parenDepth--;
        case '[':
          bracketDepth++;
        case ']':
          if (bracketDepth > 0) bracketDepth--;
        case '{':
          braceDepth++;
        case '}':
          if (braceDepth > 0) braceDepth--;
        case ':':
          if (parenDepth == 0 && bracketDepth == 0 && braceDepth == 0) {
            return i;
          }
      }
    }
    return -1;
  }

  static String? _stringValue(String? raw, Map<String, String> constants) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    final literal = RegExp(r'^"([^"\r\n]*)"$').firstMatch(trimmed);
    if (literal != null) return literal.group(1);
    if (RegExp(r'^[A-Za-z_]\w*$').hasMatch(trimmed)) {
      return constants[trimmed];
    }
    return null;
  }

  static List<String> _stringListValue(
    String? raw,
    Map<String, String> constants,
  ) {
    if (raw == null) return const [];
    final trimmed = raw.trim();
    if (!trimmed.startsWith('[') || !trimmed.endsWith(']')) return const [];
    final inner = trimmed.substring(1, trimmed.length - 1);
    final code = SwiftPmManifestLexer.swiftCodeMask(inner);
    final values = <String>[];
    for (final item in _splitTopLevelComma(inner, code)) {
      final str = _stringValue(item, constants);
      if (str != null && str.isNotEmpty) values.add(str);
    }
    return List.unmodifiable(values);
  }

  static String? _resolveArrayText(
    String? value,
    String fullSource,
    List<bool> fullCode,
  ) {
    if (value == null) return null;
    final trimmed = value.trim();
    if (trimmed.startsWith('[') && trimmed.endsWith(']')) return trimmed;
    if (!RegExp(r'^[A-Za-z_]\w*$').hasMatch(trimmed)) return null;
    final pattern = RegExp('\\b(?:let|var)\\s+${RegExp.escape(trimmed)}\\b');
    for (final match in pattern.allMatches(fullSource)) {
      if (!fullCode[match.start]) continue;
      final equalsIndex = fullSource.indexOf('=', match.end);
      if (equalsIndex < 0) continue;
      final openBracket = fullSource.indexOf('[', equalsIndex);
      if (openBracket < 0) continue;
      final between = _stripComments(
        fullSource.substring(equalsIndex + 1, openBracket),
      ).trim();
      if (between.isNotEmpty) continue;
      final closeBracket = _indexOfMatchingDelimiter(
        fullSource,
        openBracket,
        fullCode,
      );
      if (closeBracket > openBracket) {
        return fullSource.substring(openBracket, closeBracket + 1);
      }
    }
    return null;
  }

  static List<SwiftPmProductInfo> _parseProductsFallback(
    String arrayText,
    Map<String, String> constants,
  ) {
    final inner = arrayText.substring(1, arrayText.length - 1);
    final code = SwiftPmManifestLexer.swiftCodeMask(inner);
    final products = <SwiftPmProductInfo>[];
    for (final entry in _splitTopLevelComma(inner, code)) {
      final parsed = _parseProductEntryFallback(entry, constants);
      if (parsed != null) products.add(parsed);
    }
    return List.unmodifiable(products);
  }

  static List<SwiftPmProductInfo> _parseStandaloneProductsFallback(
    String source,
    List<bool> code,
    Map<String, String> constants,
  ) {
    final products = <SwiftPmProductInfo>[];
    for (final callName in ['.library', '.executable']) {
      for (final call in SwiftPmManifestLexer.swiftCalls(source, callName)) {
        if (!code[call.start]) continue;
        final parsed = _parseProductEntryFallback(call.text, constants);
        if (parsed != null) products.add(parsed);
      }
    }
    return List.unmodifiable(products);
  }

  static SwiftPmProductInfo? _parseProductEntryFallback(
    String entry,
    Map<String, String> constants,
  ) {
    final trimmed = _stripComments(entry).trim();
    final isLibrary =
        trimmed.startsWith('.library(') ||
        RegExp(r'^(?:Product\s*\.)?\.?library\s*\(').hasMatch(trimmed);
    final isExecutable =
        !isLibrary &&
        (trimmed.startsWith('.executable(') ||
            RegExp(r'^(?:Product\s*\.)?\.?executable\s*\(').hasMatch(trimmed));
    if (!isLibrary && !isExecutable) return null;

    final args = _splitCallArguments(
      trimmed,
      SwiftPmManifestLexer.swiftCodeMask(trimmed),
    );
    final name = _stringValue(args['name'], constants);
    if (name == null || name.isEmpty) return null;
    final targets = _stringListValue(args['targets'], constants);
    SwiftPmLibraryKind? libraryKind;
    if (isLibrary) {
      final rawType = args['type']?.trim();
      libraryKind = switch (rawType) {
        '.dynamic' => SwiftPmLibraryKind.dynamic,
        '.static' => SwiftPmLibraryKind.static,
        '.automatic' || null => SwiftPmLibraryKind.automatic,
        _ => null,
      };
    }
    return SwiftPmProductInfo(
      name: name,
      kind: isLibrary
          ? SwiftPmProductKind.library
          : SwiftPmProductKind.executable,
      libraryKind: libraryKind,
      targets: targets,
    );
  }

  static List<SwiftPmTargetInfo> _parseTargetsFallback(
    String arrayText,
    Map<String, String> constants,
  ) {
    final inner = arrayText.substring(1, arrayText.length - 1);
    final code = SwiftPmManifestLexer.swiftCodeMask(inner);
    final targets = <SwiftPmTargetInfo>[];
    for (final entry in _splitTopLevelComma(inner, code)) {
      final parsed = _parseTargetEntryFallback(entry, constants);
      if (parsed != null) targets.add(parsed);
    }
    return List.unmodifiable(targets);
  }

  static SwiftPmTargetInfo? _parseTargetEntryFallback(
    String entry,
    Map<String, String> constants,
  ) {
    final trimmed = _stripComments(entry).trim();
    final typeMatch = RegExp(
      r'^(?:Target\s*\.)?\.(target|executableTarget|testTarget|macro|plugin|binaryTarget|systemLibrary)\s*\(',
    ).firstMatch(trimmed);
    if (typeMatch == null) return null;

    final type = switch (typeMatch.group(1)) {
      'target' => SwiftPmTargetType.regular,
      'executableTarget' => SwiftPmTargetType.executable,
      'testTarget' => SwiftPmTargetType.test,
      'macro' => SwiftPmTargetType.macro,
      'plugin' => SwiftPmTargetType.plugin,
      'binaryTarget' => SwiftPmTargetType.binary,
      'systemLibrary' => SwiftPmTargetType.system,
      _ => null,
    };
    if (type == null) return null;

    final args = _splitCallArguments(
      trimmed,
      SwiftPmManifestLexer.swiftCodeMask(trimmed),
    );
    final name = _stringValue(args['name'], constants);
    if (name == null || name.isEmpty) return null;
    final path = _stringValue(args['path'], constants);

    return SwiftPmTargetInfo(
      name: name,
      type: type,
      path: path,
      resources: _parseResourcesFallback(args['resources'], constants),
      dependencies: _parseDependenciesFallback(args['dependencies'], constants),
    );
  }

  static List<SwiftPmResourceInfo> _parseResourcesFallback(
    String? raw,
    Map<String, String> constants,
  ) {
    if (raw == null) return const [];
    final trimmed = raw.trim();
    if (!trimmed.startsWith('[') || !trimmed.endsWith(']')) return const [];
    final inner = trimmed.substring(1, trimmed.length - 1);
    final code = SwiftPmManifestLexer.swiftCodeMask(inner);
    final resources = <SwiftPmResourceInfo>[];
    for (final item in _splitTopLevelComma(inner, code)) {
      final itemTrimmed = _stripComments(item).trim();
      final match = RegExp(
        r'^\.(process|copy|embedInCode)\s*\(',
      ).firstMatch(itemTrimmed);
      if (match == null) continue;
      final rule = switch (match.group(1)) {
        'process' => SwiftPmResourceRule.process,
        'copy' => SwiftPmResourceRule.copy,
        'embedInCode' => SwiftPmResourceRule.embedInCode,
        _ => null,
      };
      if (rule == null) continue;
      final open = itemTrimmed.indexOf('(');
      if (open < 0) continue;
      final itemCode = SwiftPmManifestLexer.swiftCodeMask(itemTrimmed);
      final close = _indexOfMatchingDelimiter(itemTrimmed, open, itemCode);
      if (close <= open) continue;
      final argInner = itemTrimmed.substring(open + 1, close);
      final argParts = _splitTopLevelComma(
        argInner,
        SwiftPmManifestLexer.swiftCodeMask(argInner),
      );
      if (argParts.isEmpty) continue;
      final path = _stringValue(argParts.first, constants);
      if (path == null || path.isEmpty) continue;
      resources.add(SwiftPmResourceInfo(path: path, rule: rule));
    }
    return List.unmodifiable(resources);
  }

  static List<SwiftPmTargetDependencyInfo> _parseDependenciesFallback(
    String? raw,
    Map<String, String> constants,
  ) {
    if (raw == null) return const [];
    final trimmed = raw.trim();
    if (!trimmed.startsWith('[') || !trimmed.endsWith(']')) return const [];
    final inner = trimmed.substring(1, trimmed.length - 1);
    final code = SwiftPmManifestLexer.swiftCodeMask(inner);
    final deps = <SwiftPmTargetDependencyInfo>[];
    for (final item in _splitTopLevelComma(inner, code)) {
      final itemTrimmed = _stripComments(item).trim();
      final stringDep = _stringValue(itemTrimmed, constants);
      if (stringDep != null && stringDep.isNotEmpty) {
        deps.add(
          SwiftPmTargetDependencyInfo(
            kind: SwiftPmTargetDependencyKind.byName,
            name: stringDep,
          ),
        );
        continue;
      }
      final depMatch = RegExp(
        r'^\.(target|byName|product)\s*\(',
      ).firstMatch(itemTrimmed);
      if (depMatch == null) continue;
      final args = _splitCallArguments(
        itemTrimmed,
        SwiftPmManifestLexer.swiftCodeMask(itemTrimmed),
      );
      switch (depMatch.group(1)) {
        case 'target':
          final name = _stringValue(args['name'], constants);
          if (name != null && name.isNotEmpty) {
            deps.add(
              SwiftPmTargetDependencyInfo(
                kind: SwiftPmTargetDependencyKind.target,
                name: name,
              ),
            );
          }
        case 'byName':
          final name = _stringValue(args['name'], constants);
          if (name != null && name.isNotEmpty) {
            deps.add(
              SwiftPmTargetDependencyInfo(
                kind: SwiftPmTargetDependencyKind.byName,
                name: name,
              ),
            );
          }
        case 'product':
          final name = _stringValue(args['name'], constants);
          final pkg = _stringValue(args['package'], constants);
          if (name != null &&
              name.isNotEmpty &&
              pkg != null &&
              pkg.isNotEmpty) {
            deps.add(
              SwiftPmTargetDependencyInfo(
                kind: SwiftPmTargetDependencyKind.product,
                name: name,
                package: pkg,
              ),
            );
          }
      }
    }
    return List.unmodifiable(deps);
  }
}

/// Inspects a SwiftPM package using `swift package dump-package` with an
/// optional pure-text fallback for offline/fast checks.
@internal
final class SwiftPmManifestInspector<T extends PlatformHostInterface> {
  SwiftPmManifestInspector({
    required this.runner,
    required this.hostPolicy,
    this.runProcess,
  });

  final ProcessRunner<T> runner;
  final SwiftPmHostPolicy hostPolicy;
  final Future<CapturedProcess> Function(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  })?
  runProcess;

  /// Runs `swift package dump-package` in [packageDirectory] and parses the
  /// resulting JSON into [SwiftPmManifestInfo].
  Future<SwiftPmManifestInfo> dumpPackage(String packageDirectory) async {
    final executable = runProcess != null
        ? hostPolicy.packageTool
        : await runner.locateTool(hostPolicy.packageTool);
    final arguments = [...hostPolicy.packagePrefix, 'dump-package'];
    final result = runProcess != null
        ? await runProcess!(
            executable,
            arguments,
            workingDirectory: packageDirectory,
          )
        : await runner.run(
            executable,
            arguments,
            workingDirectory: packageDirectory,
          );
    if (result.exitCode != 0) {
      final details = result.stderr.trim().isNotEmpty
          ? result.stderr.trim()
          : result.stdout.trim();
      throw XcrossError(
        'swift package dump-package failed (exit ${result.exitCode})'
        '${details.isEmpty ? '' : ': $details'}',
      );
    }
    return SwiftPmManifestInfo.fromDumpPackageJson(result.stdout);
  }

  /// Parses [manifestFileName] in [packageDirectory] via [parseManifestFallback].
  SwiftPmManifestInfo inspectFallback(
    String packageDirectory, {
    String manifestFileName = 'Package.swift',
  }) {
    final manifestPath = runner.host.paths.context.join(
      packageDirectory,
      manifestFileName,
    );
    final file = runner.host.fileSystem.file(manifestPath);
    if (!file.existsSync()) {
      throw XcrossError('SwiftPM manifest not found: $manifestPath');
    }
    return SwiftPmManifestInfo.parseManifestFallback(file.readAsStringSync());
  }

  /// Tries [dumpPackage] and falls back to [inspectFallback] on error.
  Future<SwiftPmManifestInfo> inspectWithFallback(
    String packageDirectory, {
    String manifestFileName = 'Package.swift',
    void Function(String message)? warn,
  }) async {
    try {
      return await dumpPackage(packageDirectory);
    } on Object catch (error) {
      warn?.call('Falling back to static Package.swift inspection ($error).');
      return inspectFallback(
        packageDirectory,
        manifestFileName: manifestFileName,
      );
    }
  }
}
