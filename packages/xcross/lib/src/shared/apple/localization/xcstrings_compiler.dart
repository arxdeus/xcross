// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/errors/errors.dart';

/// In-memory compiled output of an `.xcstrings` String Catalog.
@internal
@immutable
final class XcstringsCompileOutput {
  const XcstringsCompileOutput({
    required this.sourceLanguage,
    required this.tableName,
    required this.stringsByLanguage,
    required this.stringsDictsByLanguage,
    this.warnings = const [],
  });

  final String sourceLanguage;
  final String tableName;

  /// Per-language `.strings` key/value pairs (`lang -> {key: value}`).
  final Map<String, Map<String, String>> stringsByLanguage;

  /// Per-language `.stringsdict` plist dictionaries (`lang -> plistDict`).
  final Map<String, Map<String, Object?>> stringsDictsByLanguage;

  /// Non-fatal diagnostics (for example unsupported device variations).
  final List<String> warnings;

  /// Serializes [stringsByLanguage]`[language]` in UTF-8 quoted `.strings`
  /// format, or returns null when [language] has no `.strings` entries.
  String? formatStringsFile(String language) {
    final entries = stringsByLanguage[language];
    if (entries == null || entries.isEmpty) return null;
    final keys = entries.keys.toList()..sort();
    final buffer = StringBuffer();
    for (final key in keys) {
      buffer
        ..write('"')
        ..write(XcstringsCompiler.escapeDotStrings(key))
        ..write('" = "')
        ..write(XcstringsCompiler.escapeDotStrings(entries[key]!))
        ..writeln('";');
    }
    return buffer.toString();
  }

  /// Serializes [stringsDictsByLanguage]`[language]` as an XML `.stringsdict`
  /// property list, or returns null when [language] has no plural rules.
  String? formatStringsDictFile(String language) {
    final dict = stringsDictsByLanguage[language];
    if (dict == null || dict.isEmpty) return null;
    final sorted = <String, Object?>{
      for (final key in dict.keys.toList()..sort()) key: dict[key],
    };
    return PropertyListSerialization.stringWithPropertyList(sorted);
  }
}

/// Result of compiling an `.xcstrings` catalog to disk.
@internal
@immutable
final class XcstringsCompileResult {
  const XcstringsCompileResult({
    required this.sourceLanguage,
    required this.tableName,
    required this.generatedFiles,
    required this.stringsByLanguage,
    required this.stringsDictsByLanguage,
    this.warnings = const [],
  });

  final String sourceLanguage;
  final String tableName;

  /// Sorted paths of all generated `.strings` and `.stringsdict` files.
  final List<String> generatedFiles;
  final Map<String, Map<String, String>> stringsByLanguage;
  final Map<String, Map<String, Object?>> stringsDictsByLanguage;
  final List<String> warnings;
}

/// Pure-Dart compiler from Xcode `.xcstrings` String Catalog JSON to
/// `<lang>.lproj/<TableName>.strings` and `<lang>.lproj/<TableName>.stringsdict`.
@internal
final class XcstringsCompiler {
  XcstringsCompiler({required this.fileSystem, required this.paths});

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  static const _pluralOrder = ['zero', 'one', 'two', 'few', 'many', 'other'];

  // Matches `%#@var@` and `%1$#@var@` substitution placeholders.
  static final _substitutionPlaceholderPattern = RegExp(r'%(?:\d+\$)?#@[^@]+@');

  // Matches `%%` first so escaped percent signs are skipped, then printf
  // conversion specifiers with optional positional `<n>$` and length modifiers.
  static final _printfPattern = RegExp(
    r'%%|%(?:(\d+)\$)?[-+# 0]*\*?(?:\d+|\*)?(?:\.(?:\d+|\*))?(hh|h|ll|l|j|z|t|L)?([diuoxXfFeEgGaAcspn@])',
  );

  /// Compiles the `.xcstrings` file at [xcstringsPath] into `<lang>.lproj/`
  /// directories under [outputDirectory].
  ///
  /// Uses [tableName] when provided, otherwise derives it from the stem of
  /// [xcstringsPath] (for example `Localizable.xcstrings` -> `Localizable`).
  Future<XcstringsCompileResult> compileFile({
    required String xcstringsPath,
    required String outputDirectory,
    String? tableName,
  }) async {
    final normalizedInput = paths.normalize(xcstringsPath);
    final file = fileSystem.file(normalizedInput);
    if (!file.existsSync()) {
      throw XcrossError('String catalog not found: $normalizedInput');
    }
    final resolvedTable =
        tableName ?? paths.basenameWithoutExtension(normalizedInput);
    if (resolvedTable.isEmpty) {
      throw XcrossError(
        'Cannot determine localization table name from "$normalizedInput".',
      );
    }

    final output = render(await file.readAsString(), tableName: resolvedTable);
    final languages = <String>{
      ...output.stringsByLanguage.keys,
      ...output.stringsDictsByLanguage.keys,
    }.toList()..sort();

    final generatedFiles = <String>[];
    for (final lang in languages) {
      final lprojDir = paths.join(outputDirectory, '$lang.lproj');
      final stringsContent = output.formatStringsFile(lang);
      final stringsDictContent = output.formatStringsDictFile(lang);
      if (stringsContent == null && stringsDictContent == null) continue;
      await fileSystem.directory(lprojDir).create(recursive: true);

      if (stringsContent != null) {
        final stringsPath = paths.join(lprojDir, '$resolvedTable.strings');
        await fileSystem.file(stringsPath).writeAsString(stringsContent);
        generatedFiles.add(stringsPath);
      }
      if (stringsDictContent != null) {
        final dictPath = paths.join(lprojDir, '$resolvedTable.stringsdict');
        await fileSystem.file(dictPath).writeAsString(stringsDictContent);
        generatedFiles.add(dictPath);
      }
    }

    return XcstringsCompileResult(
      sourceLanguage: output.sourceLanguage,
      tableName: output.tableName,
      generatedFiles: generatedFiles,
      stringsByLanguage: output.stringsByLanguage,
      stringsDictsByLanguage: output.stringsDictsByLanguage,
      warnings: output.warnings,
    );
  }

  /// Parses [jsonContent] and builds per-language `.strings` and `.stringsdict`
  /// tables in memory without touching the filesystem.
  static XcstringsCompileOutput render(
    String jsonContent, {
    required String tableName,
  }) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonContent);
    } on FormatException catch (error) {
      throw FormatException('Malformed xcstrings JSON: ${error.message}');
    }
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('String catalog root must be a JSON object');
    }

    final sourceLanguage = decoded['sourceLanguage'];
    if (sourceLanguage is! String || sourceLanguage.isEmpty) {
      throw const FormatException(
        'String catalog is missing a non-empty "sourceLanguage"',
      );
    }
    _validateLanguageCode(sourceLanguage);

    final version = decoded['version'];
    if (version != null && version is! String) {
      throw const FormatException('String catalog "version" must be a string');
    }
    // Xcode bumps the minor version when a catalog uses a newer optional key
    // (Xcode 26 writes "1.1"); the layout read here is the same across 1.x.
    if (version is String && !RegExp(r'^1(\.\d+)?$').hasMatch(version)) {
      throw FormatException('Unsupported xcstrings version "$version"');
    }

    final rawStrings = decoded['strings'];
    if (rawStrings != null && rawStrings is! Map<String, Object?>) {
      throw const FormatException('String catalog "strings" must be an object');
    }
    final stringsMap = rawStrings as Map<String, Object?>? ?? const {};

    final stringsByLanguage = <String, Map<String, String>>{};
    final stringsDictsByLanguage = <String, Map<String, Object?>>{};
    final warnings = <String>[];

    void putString(String lang, String key, String value) {
      (stringsByLanguage[lang] ??= <String, String>{})[key] = value;
    }

    void putDict(String lang, String key, Map<String, Object?> entry) {
      (stringsDictsByLanguage[lang] ??= <String, Object?>{})[key] = entry;
    }

    final sortedKeys = stringsMap.keys.toList()..sort();
    for (final key in sortedKeys) {
      final rawEntry = stringsMap[key];
      if (rawEntry is! Map<String, Object?>) {
        throw FormatException(
          'String catalog entry "$key" must be a JSON object',
        );
      }
      final rawLocalizations = rawEntry['localizations'];
      if (rawLocalizations != null &&
          rawLocalizations is! Map<String, Object?>) {
        throw FormatException(
          'String catalog entry "$key" localizations must be an object',
        );
      }
      final localizations =
          rawLocalizations as Map<String, Object?>? ?? const {};

      // Xcode often inserts an empty `"" : {}` placeholder in fresh catalogs.
      if (key.isEmpty && localizations.isEmpty) continue;

      final languages = <String>{sourceLanguage, ...localizations.keys}.toList()
        ..sort();
      for (final lang in languages) {
        _validateLanguageCode(lang);
        final isSource = lang == sourceLanguage;
        final rawLoc = localizations[lang];
        if (rawLoc == null) {
          if (isSource) putString(lang, key, key);
          continue;
        }
        if (rawLoc is! Map<String, Object?>) {
          throw FormatException(
            'Localization "$lang" for "$key" must be a JSON object',
          );
        }
        _compileLocalization(
          key: key,
          lang: lang,
          isSource: isSource,
          localization: rawLoc,
          putString: putString,
          putDict: putDict,
          warnings: warnings,
        );
      }
    }

    return XcstringsCompileOutput(
      sourceLanguage: sourceLanguage,
      tableName: tableName,
      stringsByLanguage: stringsByLanguage,
      stringsDictsByLanguage: stringsDictsByLanguage,
      warnings: warnings,
    );
  }

  /// Escapes `\`, `"`, `\n`, `\r`, and `\t` for UTF-8 `.strings` literals.
  static String escapeDotStrings(String value) {
    final buffer = StringBuffer();
    for (var i = 0; i < value.length; i++) {
      final ch = value[i];
      switch (ch) {
        case r'\':
          buffer.write(r'\\');
        case '"':
          buffer.write(r'\"');
        case '\n':
          buffer.write(r'\n');
        case '\r':
          buffer.write(r'\r');
        case '\t':
          buffer.write(r'\t');
        default:
          buffer.write(ch);
      }
    }
    return buffer.toString();
  }

  static void _compileLocalization({
    required String key,
    required String lang,
    required bool isSource,
    required Map<String, Object?> localization,
    required void Function(String lang, String key, String value) putString,
    required void Function(String lang, String key, Map<String, Object?> entry)
    putDict,
    required List<String> warnings,
  }) {
    final substitutions = localization['substitutions'];
    final hasSubstitutions =
        substitutions is Map<String, Object?> && substitutions.isNotEmpty;

    final variations = localization['variations'];
    if (variations is Map<String, Object?>) {
      final device = variations['device'];
      if (device is Map<String, Object?> && device.isNotEmpty) {
        final deviceResult = _compileDeviceVariations(
          key: key,
          lang: lang,
          device: device,
          substitutions: hasSubstitutions ? substitutions : null,
          warnings: warnings,
        );
        if (deviceResult.deviceRules.isNotEmpty) {
          putDict(lang, key, {
            'NSStringDeviceSpecificRuleType': deviceResult.deviceRules,
          });
        }
        if (deviceResult.fallbackString != null) {
          putString(lang, key, deviceResult.fallbackString!);
        }
        if (deviceResult.deviceRules.isNotEmpty ||
            deviceResult.fallbackString != null) {
          return;
        }
      }
    }

    if (hasSubstitutions) {
      final unit = _readStringUnit(localization['stringUnit']);
      final compiled = _compileSubstitutions(
        key: key,
        lang: lang,
        formatTemplate: unit?.value,
        substitutions: substitutions,
        warnings: warnings,
      );
      if (compiled != null) {
        putDict(lang, key, compiled);
        return;
      }
    }

    if (variations is Map<String, Object?>) {
      final plural = variations['plural'];
      if (plural is Map<String, Object?> && plural.isNotEmpty) {
        final compiledPlural = _compilePluralDict(key: key, plural: plural);
        if (compiledPlural != null) {
          putDict(lang, key, compiledPlural);
          return;
        }
      }
    }

    final unit = _readStringUnit(localization['stringUnit']);
    if (unit == null) {
      if (isSource) putString(lang, key, key);
      return;
    }
    final isUntranslatedNew = unit.state == 'new' && unit.value.isEmpty;
    if (isUntranslatedNew) {
      if (isSource) putString(lang, key, key);
      return;
    }
    putString(lang, key, unit.value);
  }

  static ({Map<String, Object?> deviceRules, String? fallbackString})
  _compileDeviceVariations({
    required String key,
    required String lang,
    required Map<String, Object?> device,
    required Map<String, Object?>? substitutions,
    required List<String> warnings,
  }) {
    final deviceRules = <String, Object?>{};
    String? fallbackString;
    final idioms = device.keys.toList()..sort();
    for (final idiom in idioms) {
      final rawEntry = device[idiom];
      if (rawEntry is! Map<String, Object?>) continue;
      if (idiom == 'other') {
        final unit = _readStringUnit(rawEntry['stringUnit']);
        if (unit != null && !(unit.state == 'new' && unit.value.isEmpty)) {
          fallbackString = unit.value;
        }
        continue;
      }
      final nestedVariations = rawEntry['variations'];
      if (nestedVariations is Map<String, Object?>) {
        final nestedPlural = nestedVariations['plural'];
        if (nestedPlural is Map<String, Object?> && nestedPlural.isNotEmpty) {
          final compiledPlural = _compilePluralDict(
            key: key,
            plural: nestedPlural,
          );
          if (compiledPlural != null) {
            deviceRules[idiom] = compiledPlural;
            continue;
          }
        }
      }
      final unit = _readStringUnit(rawEntry['stringUnit']);
      if (unit == null || (unit.state == 'new' && unit.value.isEmpty)) {
        continue;
      }
      if (substitutions != null && substitutions.isNotEmpty) {
        final compiledSub = _compileSubstitutions(
          key: key,
          lang: lang,
          formatTemplate: unit.value,
          substitutions: substitutions,
          warnings: warnings,
        );
        if (compiledSub != null) {
          deviceRules[idiom] = compiledSub;
          continue;
        }
      }
      deviceRules[idiom] = unit.value;
    }
    return (deviceRules: deviceRules, fallbackString: fallbackString);
  }

  static Map<String, Object?>? _compilePluralDict({
    required String key,
    required Map<String, Object?> plural,
  }) {
    final variants = _extractPluralVariants(plural);
    if (variants.isEmpty) return null;
    final spec = _detectPluralFormatSpecifier(key, variants.values);
    final positional = spec.position > 1;
    final formatKey = positional ? '%${spec.position}\$#@arg1@' : '%#@arg1@';
    return {
      'NSStringLocalizedFormatKey': formatKey,
      'arg1': <String, Object?>{
        'NSStringFormatSpecTypeKey': 'NSStringPluralRuleType',
        'NSStringFormatValueTypeKey': spec.valueType,
        for (final category in _orderedCategories(variants.keys))
          category: positional
              ? _reindexSequentialSpecifiers(variants[category]!)
              : variants[category]!,
      },
    };
  }

  static Map<String, Object?>? _compileSubstitutions({
    required String key,
    required String lang,
    required String? formatTemplate,
    required Map<String, Object?> substitutions,
    required List<String> warnings,
  }) {
    final templateProvided =
        formatTemplate != null && formatTemplate.isNotEmpty;
    var localizedFormat = templateProvided ? formatTemplate : '';
    final synthesizedParts = <({int? argNum, String varName, String token})>[];
    final dict = <String, Object?>{};
    final varNames = substitutions.keys.toList()..sort();
    final multiple = varNames.length > 1;
    final hasExtraSpecifiers =
        (templateProvided &&
            _countPrintfSpecifiers(
                  _stripSubstitutionPlaceholders(localizedFormat),
                ) >
                0) ||
        _countPrintfSpecifiers(key) > 1;

    for (final varName in varNames) {
      final rawSub = substitutions[varName];
      if (rawSub is! Map<String, Object?>) continue;
      final rawVariations = rawSub['variations'];
      if (rawVariations is! Map<String, Object?>) continue;
      final rawPlural = rawVariations['plural'];
      if (rawPlural is! Map<String, Object?>) continue;
      final variants = _extractPluralVariants(rawPlural);
      if (variants.isEmpty) continue;

      final rawArgNum = rawSub['argNum'];
      final argNum = rawArgNum is int ? rawArgNum : null;
      final rawSpec = rawSub['formatSpecifier'];
      final specifier = rawSpec is String && rawSpec.isNotEmpty
          ? rawSpec
          : 'lld';
      final alreadyPositionalInTemplate =
          templateProvided &&
          argNum != null &&
          localizedFormat.contains('%$argNum\$#@$varName@');
      final usePositional =
          argNum != null &&
          (multiple ||
              argNum > 1 ||
              hasExtraSpecifiers ||
              alreadyPositionalInTemplate);
      final replacementSpecifier = usePositional
          ? '%$argNum\$$specifier'
          : '%$specifier';

      if (!templateProvided) {
        synthesizedParts.add((
          argNum: argNum,
          varName: varName,
          token: usePositional ? '%$argNum\$#@$varName@' : '%#@$varName@',
        ));
      } else if (usePositional) {
        localizedFormat = localizedFormat.replaceAll(
          '%#@$varName@',
          '%$argNum\$#@$varName@',
        );
      }

      dict[varName] = <String, Object?>{
        'NSStringFormatSpecTypeKey': 'NSStringPluralRuleType',
        'NSStringFormatValueTypeKey': specifier,
        for (final category in _orderedCategories(variants.keys))
          category: variants[category]!.replaceAll(
            '%arg',
            replacementSpecifier,
          ),
      };
    }

    if (dict.isEmpty) {
      warnings.add(
        'Substitution entry for "$key" ($lang) has no plural rules.',
      );
      return null;
    }
    if (!templateProvided) {
      synthesizedParts.sort((a, b) {
        final leftArg = a.argNum ?? 1 << 30;
        final rightArg = b.argNum ?? 1 << 30;
        final byArg = leftArg.compareTo(rightArg);
        return byArg != 0 ? byArg : a.varName.compareTo(b.varName);
      });
      localizedFormat = [
        for (final part in synthesizedParts) part.token,
      ].join(' ');
    }
    return <String, Object?>{
      'NSStringLocalizedFormatKey': localizedFormat,
      ...dict,
    };
  }

  static String _stripSubstitutionPlaceholders(String text) =>
      text.replaceAll(_substitutionPlaceholderPattern, '');

  static int _countPrintfSpecifiers(String text) {
    var count = 0;
    for (final match in _printfPattern.allMatches(text)) {
      if (match.group(0) != '%%') count++;
    }
    return count;
  }

  static String _reindexSequentialSpecifiers(String text) {
    var nextSequential = 1;
    return text.replaceAllMapped(_printfPattern, (match) {
      final full = match.group(0)!;
      if (full == '%%') return full;
      if (match.group(1) != null) return full;
      return '%${nextSequential++}\$${full.substring(1)}';
    });
  }

  static Map<String, String> _extractPluralVariants(
    Map<String, Object?> rawPlural,
  ) {
    final variants = <String, String>{};
    for (final entry in rawPlural.entries) {
      final valueMap = entry.value;
      if (valueMap is! Map<String, Object?>) continue;
      final unit = _readStringUnit(valueMap['stringUnit']);
      if (unit == null) continue;
      if (unit.state == 'new' && unit.value.isEmpty) continue;
      variants[entry.key] = unit.value;
    }
    return variants;
  }

  static ({String? state, String value})? _readStringUnit(Object? raw) {
    if (raw is! Map<String, Object?>) return null;
    final value = raw['value'];
    if (value is! String) return null;
    final state = raw['state'];
    return (state: state is String ? state : null, value: value);
  }

  static List<String> _orderedCategories(Iterable<String> present) {
    final set = present.toSet();
    final ordered = [
      for (final category in _pluralOrder)
        if (set.remove(category)) category,
      ...set.toList()..sort(),
    ];
    return ordered;
  }

  static ({int position, String valueType}) _detectPluralFormatSpecifier(
    String key,
    Iterable<String> variantValues,
  ) {
    for (final candidate in [key, ...variantValues]) {
      final found = _firstNumericSpecifier(candidate);
      if (found != null) return found;
    }
    return const (position: 1, valueType: 'lld');
  }

  static ({int position, String valueType})? _firstNumericSpecifier(
    String text,
  ) {
    var nextSequential = 1;
    for (final match in _printfPattern.allMatches(text)) {
      if (match.group(0) == '%%') continue;
      final positional = match.group(1);
      final position = positional != null
          ? int.parse(positional)
          : nextSequential++;
      final length = match.group(2) ?? '';
      final conv = match.group(3)!;
      if (conv != '@' && conv != 's' && conv != 'c' && conv != 'p') {
        return (position: position, valueType: '$length$conv');
      }
    }
    return null;
  }

  static void _validateLanguageCode(String language) {
    if (language.isEmpty ||
        language.contains('/') ||
        language.contains(r'\') ||
        language.contains('..')) {
      throw FormatException('Invalid localization language code "$language"');
    }
  }
}
