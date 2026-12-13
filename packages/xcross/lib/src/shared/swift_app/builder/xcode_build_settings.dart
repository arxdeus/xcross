// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/apple/build_settings/xcconfig.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';
import 'package:xcross/src/target/shared/swift_app/swift_app_target.dart';

/// Fully evaluated Xcode target build settings, keeping both scalar values and
/// space-preserving string lists for flag/path settings.
@internal
final class ResolvedTargetSettings {
  const ResolvedTargetSettings({
    required this.configurationName,
    required this.values,
    required this.listValues,
  });

  final String configurationName;
  final Map<String, String> values;
  final Map<String, List<String>> listValues;

  /// Expands Xcode `$(VAR)` references (and modifiers like `:rfc1034identifier`)
  /// against this target's evaluated setting map.
  String expand(String raw) =>
      XcodeBuildSettingsEvaluator.expandWithModifiers(raw, values);

  /// Returns an evaluated scalar setting, or null when missing/empty.
  String? string(String key) {
    final raw = values[key]?.trim();
    if (raw == null || raw.isEmpty) return null;
    return raw;
  }

  /// Evaluates a boolean Xcode setting (`YES`/`1`/`true` vs `NO`/`0`/`false`).
  bool flag(String key, {bool defaultValue = false}) {
    final raw = string(key)?.toLowerCase();
    if (raw == null) return defaultValue;
    if (raw == 'yes' || raw == 'true' || raw == '1') return true;
    if (raw == 'no' || raw == 'false' || raw == '0') return false;
    return defaultValue;
  }

  /// Returns an evaluated list setting preserving individual space-containing
  /// path entries while stripping `$(inherited)`.
  List<String> list(String key) {
    final explicitList = listValues[key];
    if (explicitList != null) {
      return explicitList;
    }
    return SwiftBuildHelpers.splitSettingList(values[key]);
  }
}

/// Evaluates layered `.xcconfig` files, `[sdk=]`/`[config=]`/`[arch=]`
/// conditional settings, `$(inherited)`, and `$(VAR)` expansions for an Xcode
/// target.
@internal
final class XcodeBuildSettingsEvaluator {
  const XcodeBuildSettingsEvaluator({
    required this.fileSystem,
    required this.paths,
  });

  static final RegExp _conditionalKey = RegExp(
    r'^([^\[\]]+)((?:\[[^\]]+\])+)$',
  );
  static final RegExp _singleBracket = RegExp(r'\[([^\]]+)\]');
  static final RegExp _inheritedPattern = RegExp(
    r'\$\((?:inherited)\)|\$\{(?:inherited)\}',
  );
  static final RegExp _modifierPattern = RegExp(
    r'\$\(([A-Za-z_][A-Za-z0-9_]*):([A-Za-z0-9_]+)\)',
  );

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  /// Resolves build settings for [target] in [project] across project and target
  /// `.xcconfig` layers and `.pbxproj` build configuration maps.
  Future<ResolvedTargetSettings> evaluate<T extends PlatformHostInterface>({
    required PbxProject project,
    required PbxObject target,
    required SwiftAppTarget<T> targetPolicy,
    required String configurationName,
    required String builtProductsDir,
    required String derivedDir,
    required String sdkPath,
    bool nativePods = false,
    Map<String, String> extraOverrides = const {},
  }) async {
    final layers = project.configurationLayers(
      target,
      preferredConfiguration: configurationName,
    );
    final activeConfigName =
        layers.lastOrNull?.name ??
        layers.firstOrNull?.name ??
        configurationName;

    final targetName = target.string('name') ?? '';
    final rawProductName = target.string('productName') ?? targetName;
    final rootObj = project.object(project.rootObjectId);
    final devRegion = rootObj?.string('developmentRegion') ?? 'en';
    final projectName = paths.basenameWithoutExtension(
      _findProjectContainerPath(project),
    );

    final scalarMap = <String, String>{
      'SRCROOT': project.projectDirectory,
      'PROJECT_DIR': project.projectDirectory,
      'SOURCE_ROOT': project.projectDirectory,
      'PROJECT_NAME': projectName,
      'PROJECT': projectName,
      'TARGET_NAME': targetName,
      'PRODUCT_NAME': rawProductName,
      'CONFIGURATION': activeConfigName,
      'EFFECTIVE_PLATFORM_NAME': '-${targetPolicy.sdkConditionKey}',
      'PLATFORM_NAME': targetPolicy.sdkConditionKey,
      'ARCHS': 'arm64',
      'CURRENT_ARCH': 'arm64',
      'NATIVE_ARCH': 'arm64',
      'NATIVE_ARCH_ACTUAL': 'arm64',
      'SDKROOT': sdkPath,
      'BUILT_PRODUCTS_DIR': builtProductsDir,
      'TARGET_BUILD_DIR': builtProductsDir,
      'CONFIGURATION_BUILD_DIR': builtProductsDir,
      'DERIVED_FILE_DIR': derivedDir,
      'TEMP_DIR': derivedDir,
      'PROJECT_TEMP_DIR': derivedDir,
      'OBJROOT': derivedDir,
      'SYMROOT': builtProductsDir,
      'DEVELOPMENT_LANGUAGE': devRegion,
      'EXECUTABLE_NAME': rawProductName,
      'WRAPPER_NAME': '$rawProductName.app',
      'DEVELOPER_DIR': '',
    };
    final rawListMap = <String, List<({String text, bool preSplit})>>{};
    var hasExplicitModuleName = false;

    for (final layer in layers) {
      if (layer.xcconfig case final xcconfigPath?) {
        // Native pod products replace Xcode's generated search paths, module
        // maps and linker inputs. Keep project and target overrides intact.
        final generatedPods =
            nativePods &&
            paths.basename(xcconfigPath).startsWith('Pods-') &&
            paths.split(xcconfigPath).contains('Target Support Files');
        if (fileSystem.file(xcconfigPath).existsSync()) {
          final defaultsForXcconfig = <String, String>{
            ...scalarMap,
            for (final entry in rawListMap.entries)
              entry.key: _serializeListForInherited(entry.value),
          };
          final resolvedXcconfig = await XcconfigResolver(fileSystem, paths)
              .readFiles(
                [xcconfigPath],
                configuration: activeConfigName,
                sdk: targetPolicy.sdkConditionKey,
                defaults: defaultsForXcconfig,
              );
          for (final entry in resolvedXcconfig.entries) {
            if (generatedPods &&
                const {
                  'OTHER_LDFLAGS',
                  'FRAMEWORK_SEARCH_PATHS',
                  'LIBRARY_SEARCH_PATHS',
                  'SWIFT_INCLUDE_PATHS',
                  'LD_RUNPATH_SEARCH_PATHS',
                }.contains(entry.key)) {
              continue;
            }
            if (generatedPods &&
                const {
                  'OTHER_SWIFT_FLAGS',
                  'OTHER_CFLAGS',
                  'OTHER_CPLUSPLUSFLAGS',
                }.contains(entry.key)) {
              _assignSetting(
                entry.key,
                _podCompileFlags(entry.value),
                scalarMap: scalarMap,
                rawListMap: rawListMap,
              );
              continue;
            }
            if (entry.key == 'PRODUCT_MODULE_NAME') {
              hasExplicitModuleName = true;
            }
            final clean = _stripInherited(entry.value);
            scalarMap[entry.key] = clean;
            rawListMap[entry.key] = [(text: clean, preSplit: false)];
          }
        }
      }

      if (_applyLayerSettings(
        layer.settings,
        scalarMap: scalarMap,
        rawListMap: rawListMap,
        targetPolicy: targetPolicy,
        activeConfigName: activeConfigName,
      )) {
        hasExplicitModuleName = true;
      }
    }

    for (final entry in extraOverrides.entries) {
      if (entry.key == 'PRODUCT_MODULE_NAME') {
        hasExplicitModuleName = true;
      }
      scalarMap[entry.key] = entry.value;
      rawListMap[entry.key] = [(text: entry.value, preSplit: false)];
    }

    // Multiple passes resolve transitive Xcode variable chains such as
    // PRODUCT_BUNDLE_IDENTIFIER -> $(PRODUCT_NAME:rfc1034identifier).
    _expandScalarMap(scalarMap);
    if (!hasExplicitModuleName) {
      scalarMap['PRODUCT_MODULE_NAME'] = SwiftBuildHelpers.sanitizeModuleName(
        scalarMap['PRODUCT_NAME'] ?? rawProductName,
      );
      _expandScalarMap(scalarMap);
    }

    final expandedLists = <String, List<String>>{};
    for (final entry in rawListMap.entries) {
      final items = <String>[];
      for (final piece in entry.value) {
        final expanded = expandWithModifiers(piece.text, scalarMap);
        if (piece.preSplit) {
          final clean = _unwrapMatchingQuotes(expanded.trim());
          if (clean.isNotEmpty &&
              clean != r'$(inherited)' &&
              clean != r'${inherited}') {
            items.add(clean);
          }
        } else {
          items.addAll(SwiftBuildHelpers.splitSettingList(expanded));
        }
      }
      expandedLists[entry.key] = items;
    }

    return ResolvedTargetSettings(
      configurationName: activeConfigName,
      values: Map.unmodifiable(scalarMap),
      listValues: Map.unmodifiable(expandedLists),
    );
  }

  // The target compiler supplies the archive module maps and COCOAPODS
  // condition. Retain other host flags, including paired -Xcc arguments.
  List<String> _podCompileFlags(String value) {
    final flags = <String>[];
    for (final flag in SwiftBuildHelpers.splitSettingList(value)) {
      if (flag.startsWith('-fmodule-map-file=')) {
        if (flags.lastOrNull == '-Xcc') flags.removeLast();
      } else if (flag == 'COCOAPODS' && flags.lastOrNull == '-D') {
        flags.removeLast();
      } else if (flag != '-DCOCOAPODS') {
        flags.add(flag);
      }
    }
    return flags;
  }

  void _expandScalarMap(Map<String, String> scalarMap) {
    for (var pass = 0; pass < 4; pass++) {
      var changed = false;
      final snapshot = Map<String, String>.from(scalarMap);
      for (final entry in snapshot.entries) {
        final expanded = expandWithModifiers(entry.value, scalarMap);
        if (expanded != entry.value) {
          scalarMap[entry.key] = expanded;
          changed = true;
        }
      }
      if (!changed) break;
    }
  }

  /// Expands `$(VAR:rfc1034identifier)` and related modifiers, then delegates to
  /// [expandBuildSettings].
  static String expandWithModifiers(String raw, Map<String, String> settings) {
    final withModifiers = raw.replaceAllMapped(_modifierPattern, (match) {
      final key = match.group(1)!;
      final modifier = match.group(2)!.toLowerCase();
      final baseValue = settings[key];
      if (baseValue == null) return match.group(0)!;
      final expandedBase = expandWithModifiers(baseValue, settings);
      return switch (modifier) {
        'rfc1034identifier' => _toRfc1034Identifier(expandedBase),
        'c99extidentifier' => SwiftBuildHelpers.sanitizeModuleName(
          expandedBase,
        ),
        'lower' => expandedBase.toLowerCase(),
        'upper' => expandedBase.toUpperCase(),
        _ => expandedBase,
      };
    });
    return expandBuildSettings(withModifiers, settings);
  }

  bool _applyLayerSettings<T extends PlatformHostInterface>(
    Map<String, Object?> rawSettings, {
    required Map<String, String> scalarMap,
    required Map<String, List<({String text, bool preSplit})>> rawListMap,
    required SwiftAppTarget<T> targetPolicy,
    required String activeConfigName,
  }) {
    final unconditional = <MapEntry<String, Object?>>[];
    final conditional = <({String baseKey, int specificity, Object? value})>[];
    var assignedModuleName = false;

    for (final entry in rawSettings.entries) {
      final condMatch = _conditionalKey.firstMatch(entry.key);
      if (condMatch == null) {
        unconditional.add(entry);
        continue;
      }
      final baseKey = condMatch.group(1)!.trim();
      final spec = _matchConditionalSpecifiers(
        condMatch.group(2)!,
        targetPolicy: targetPolicy,
        activeConfigName: activeConfigName,
      );
      if (spec != null) {
        conditional.add((
          baseKey: baseKey,
          specificity: spec,
          value: entry.value,
        ));
      }
    }

    for (final entry in unconditional) {
      if (entry.key == 'PRODUCT_MODULE_NAME') assignedModuleName = true;
      _assignSetting(
        entry.key,
        entry.value,
        scalarMap: scalarMap,
        rawListMap: rawListMap,
      );
    }

    conditional.sort((a, b) => a.specificity.compareTo(b.specificity));
    for (final entry in conditional) {
      if (entry.baseKey == 'PRODUCT_MODULE_NAME') assignedModuleName = true;
      _assignSetting(
        entry.baseKey,
        entry.value,
        scalarMap: scalarMap,
        rawListMap: rawListMap,
      );
    }
    return assignedModuleName;
  }

  void _assignSetting(
    String key,
    Object? rawValue, {
    required Map<String, String> scalarMap,
    required Map<String, List<({String text, bool preSplit})>> rawListMap,
  }) {
    final prevScalar = scalarMap[key] ?? '';
    final prevList = rawListMap[key];

    if (rawValue is String) {
      final replaced = rawValue
          .replaceAll(_inheritedPattern, prevScalar)
          .trim();
      scalarMap[key] = replaced;
      final inheritedListExpr = prevList == null
          ? prevScalar
          : _serializeListForInherited(prevList);
      final listExpr = rawValue
          .replaceAll(_inheritedPattern, inheritedListExpr)
          .trim();
      rawListMap[key] = [(text: listExpr, preSplit: false)];
      return;
    }

    if (rawValue is Iterable) {
      final items = <({String text, bool preSplit})>[];
      final scalarParts = <String>[];
      for (final rawItem in rawValue) {
        final str = '$rawItem'.trim();
        if (str.isEmpty) continue;
        if (str == r'$(inherited)' || str == r'${inherited}') {
          if (prevList != null) {
            items.addAll(prevList);
          } else if (prevScalar.isNotEmpty) {
            items.add((text: prevScalar, preSplit: false));
          }
          if (prevScalar.isNotEmpty) {
            scalarParts.add(prevScalar);
          }
        } else {
          final replaced = str.replaceAll(_inheritedPattern, prevScalar).trim();
          items.add((text: replaced, preSplit: true));
          scalarParts.add(replaced);
        }
      }
      rawListMap[key] = items;
      scalarMap[key] = scalarParts.join(' ');
    }
  }

  String _serializeListForInherited(
    List<({String text, bool preSplit})> entries,
  ) {
    final parts = <String>[];
    for (final entry in entries) {
      final text = entry.text.trim();
      if (text.isEmpty) continue;
      if (entry.preSplit && RegExp(r'\s').hasMatch(text) && !_isQuoted(text)) {
        parts.add('"$text"');
      } else {
        parts.add(text);
      }
    }
    return parts.join(' ');
  }

  static bool _isQuoted(String value) =>
      value.length >= 2 &&
      ((value.startsWith('"') && value.endsWith('"')) ||
          (value.startsWith("'") && value.endsWith("'")));

  static String _unwrapMatchingQuotes(String value) =>
      _isQuoted(value) ? value.substring(1, value.length - 1) : value;

  int? _matchConditionalSpecifiers<T extends PlatformHostInterface>(
    String bracketText, {
    required SwiftAppTarget<T> targetPolicy,
    required String activeConfigName,
  }) {
    var score = 0;
    for (final match in _singleBracket.allMatches(bracketText)) {
      final expr = match.group(1)!.trim();
      final eq = expr.indexOf('=');
      final kind = eq < 0
          ? 'config'
          : expr.substring(0, eq).trim().toLowerCase();
      final pattern = eq < 0 ? expr : expr.substring(eq + 1).trim();

      switch (kind) {
        case 'sdk':
          if (!targetPolicy.matchesSdkCondition(pattern)) return null;
          score += pattern.contains('*') ? 10 : 20;
        case 'config':
          if (!_matchesWildcard(pattern, activeConfigName)) return null;
          score += pattern.contains('*') ? 5 : 15;
        case 'arch':
          if (!_matchesWildcard(pattern, 'arm64')) return null;
          score += pattern.contains('*') ? 2 : 8;
        default:
          return null;
      }
    }
    return score;
  }

  bool _matchesWildcard(String pattern, String actual) {
    final pLower = pattern.trim().toLowerCase();
    final aLower = actual.trim().toLowerCase();
    if (pLower == '*' || pLower == aLower) return true;
    if (pLower.endsWith('*')) {
      return aLower.startsWith(pLower.substring(0, pLower.length - 1));
    }
    return false;
  }

  String _findProjectContainerPath(PbxProject project) {
    final dir = fileSystem.directory(project.projectDirectory);
    if (dir.existsSync()) {
      for (final entry in dir.listSync(followLinks: false)) {
        final name = paths.basename(entry.path);
        if (paths.extension(name).toLowerCase() == '.xcodeproj') {
          return paths.join(project.projectDirectory, name);
        }
      }
    }
    return paths.join(project.projectDirectory, 'App.xcodeproj');
  }

  String _stripInherited(String value) =>
      value.replaceAll(_inheritedPattern, '').trim();

  static String _toRfc1034Identifier(String value) =>
      value.replaceAll(RegExp('[^A-Za-z0-9.-]'), '-');
}
