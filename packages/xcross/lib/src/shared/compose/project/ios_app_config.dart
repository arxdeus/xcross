// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/compose/swift/swift_host_paths.dart';
import 'package:xcross/src/shared/config/project_settings.dart';
import 'package:xcross/src/shared/errors/errors.dart';

@internal
final class IosAppConfig {
  const IosAppConfig({
    required this.productName,
    required this.bundleId,
    required this.marketingVersion,
    required this.currentProjectVersion,
    this.buildSettings = const {},
    this.infoPlistPath,
    this.undefinedBundleIdSettings = const [],
    this.configuration = 'Debug',
  });

  factory IosAppConfig.parse(String content) =>
      IosAppConfig.fromSettings(parseSettings(content));

  factory IosAppConfig.fromSettings(
    Map<String, String> values, {
    String? infoPlistBase,
    String configuration = 'Debug',
  }) {
    String expand(String value, [Set<String>? undefined]) {
      var expanded = value;
      for (var i = 0; i < 8; i++) {
        final next = expanded.replaceAllMapped(_reference, (match) {
          final parts = (match.group(1) ?? match.group(2)!).split(':');
          final name = parts.first;
          final resolved = values[name];
          if (resolved == null &&
              name.isNotEmpty &&
              !_builtInSettings.contains(name)) {
            undefined?.add(name);
          }
          return parts.skip(1).fold(resolved ?? '', _applyModifier);
        });
        if (next == expanded) break;
        expanded = next;
      }
      return expanded.replaceAll(_reference, '');
    }

    String? setting(String key, [Set<String>? undefined]) {
      final raw = values[key];
      if (raw == null) return null;
      final value = expand(raw, undefined).trim();
      return value.isEmpty ? null : value;
    }

    final bundleIdUndefined = <String>{};
    final bundleId =
        setting('PRODUCT_BUNDLE_IDENTIFIER', bundleIdUndefined) ?? '';
    final infoPlistUndefined = <String>{};
    final infoPlist = setting('INFOPLIST_FILE', infoPlistUndefined);
    return IosAppConfig(
      productName:
          setting('PRODUCT_NAME') ??
          (values.containsKey('PRODUCT_NAME')
              ? ''
              : setting('TARGET_NAME') ?? 'Runner'),
      bundleId: bundleId,
      marketingVersion: setting('MARKETING_VERSION') ?? '1.0',
      currentProjectVersion: setting('CURRENT_PROJECT_VERSION') ?? '1',
      buildSettings: {
        for (final entry in values.entries) entry.key: expand(entry.value),
      },
      infoPlistPath:
          infoPlist == null ||
              infoPlistBase == null ||
              infoPlistUndefined.isNotEmpty
          ? null
          : p.normalize(p.join(infoPlistBase, infoPlist)),
      undefinedBundleIdSettings: bundleIdUndefined.toList()..sort(),
      configuration: configuration,
    );
  }

  static const _builtInSettings = {
    'inherited',
    'TARGET_NAME',
    'PRODUCT_NAME',
    'PROJECT_NAME',
    'SRCROOT',
    'PROJECT_DIR',
    'SOURCE_ROOT',
    'CONFIGURATION',
    'EXECUTABLE_NAME',
    'PRODUCT_MODULE_NAME',
    'PRODUCT_BUNDLE_PACKAGE_TYPE',
    'DEVELOPMENT_LANGUAGE',
    'PLATFORM_NAME',
    'EFFECTIVE_PLATFORM_NAME',
    'SDKROOT',
    'SDK_NAME',
    'ARCHS',
    'CURRENT_ARCH',
    'BUILT_PRODUCTS_DIR',
    'TARGET_BUILD_DIR',
    'CONFIGURATION_BUILD_DIR',
    'BUILD_DIR',
    'DERIVED_FILE_DIR',
    'OBJROOT',
    'SYMROOT',
    'WRAPPER_NAME',
    'WRAPPER_EXTENSION',
    'FULL_PRODUCT_NAME',
    'CONTENTS_FOLDER_PATH',
    'HOME',
    'USER',
  };

  static final _reference = RegExp(r'\$(?:\(([^)]*)\)|\{([^}]*)\})');

  static String _applyModifier(String value, String modifier) =>
      switch (modifier) {
        'rfc1034identifier' => value.replaceAll(RegExp('[^A-Za-z0-9-]'), '-'),
        'c99extidentifier' => value.replaceAll(RegExp('[^A-Za-z0-9_]'), '_'),
        'lower' => value.toLowerCase(),
        'upper' => value.toUpperCase(),
        _ => value,
      };

  static Map<String, String> parseSettings(
    String content, [
    Map<String, String> base = const {},
  ]) {
    final values = <String, String>{...base};
    for (final rawLine in content.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('//') || line.startsWith('#')) {
        continue;
      }
      final suffixStart = line.indexOf('[');
      final equals = suffixStart >= 0
          ? line.indexOf('=', line.indexOf(']', suffixStart) + 1)
          : line.indexOf('=');
      if (equals < 0) continue;
      final rawKey = line.substring(0, equals).trim();
      final key = (suffixStart >= 0 ? rawKey.substring(0, suffixStart) : rawKey)
          .trim();
      values[key] = inherit(line.substring(equals + 1).trim(), values[key]);
    }
    return values;
  }

  static String inherit(String value, String? inherited) => value
      .replaceAll(RegExp(r'\$(?:\(inherited\)|\{inherited\})'), inherited ?? '')
      .trim();

  final String productName;
  final String bundleId;
  final String marketingVersion;
  final String currentProjectVersion;

  /// Every setting the xcconfig defines, with `$(VAR)` references expanded.
  /// Xcode substitutes these into Info.plist values at build time, and an
  /// app that reads configuration from its Info.plist depends on that.
  final Map<String, String> buildSettings;

  /// The app target's `INFOPLIST_FILE`, absolute, when read from its Xcode
  /// project.
  final String? infoPlistPath;

  /// Undefined settings `PRODUCT_BUNDLE_IDENTIFIER` references.
  final List<String> undefinedBundleIdSettings;

  final String configuration;
}

@internal
final class IosAppConfigLoader {
  const IosAppConfigLoader(this.files);
  final HostFileSystemInterface files;

  /// The project setting that names the iOS app directory, relative to the
  /// project root, in `xcross_project.yaml` (or `xcross:` in `pubspec.yaml`).
  static const settingKey = 'ios_app_dir';

  /// The iOS app directory of the project at [root], as an absolute path.
  ///
  /// [explicit] (`--ios-app-dir`) wins, then the [settingKey] project
  /// setting, then the layouts [directory] detects. A configured path may be
  /// absolute or relative to [root], and must exist: a typo would otherwise
  /// fall back to a different app without a word.
  String? resolve(String root, {String? explicit}) {
    final settings = ProjectSettings(fileSystem: files, projectRoot: root);
    final (source, configured) = explicit != null && explicit.isNotEmpty
        ? ('--ios-app-dir', explicit)
        : ('$settingKey in ${settings.path}', settings.read(settingKey));
    if (configured == null || configured.isEmpty) return directory(root);
    final path = p.isAbsolute(configured)
        ? p.normalize(configured)
        : p.join(root, p.normalize(configured));
    if (!files.directory(path).existsSync()) {
      throw XcrossError('$source: iOS app directory $path does not exist.');
    }
    return path;
  }

  /// The `Configuration/Config.xcconfig` of the iOS app [directory] detects.
  IosAppConfig? load(String root, {String configuration = 'Debug'}) {
    final appDir = directory(root);
    return appDir == null
        ? null
        : loadFrom(appDir, configuration: configuration);
  }

  /// The build settings of the iOS app in [appDir] for [configuration], in
  /// Xcode's order: project xcconfig, project settings, target xcconfig,
  /// target settings, over `Configuration/Config.xcconfig` when no
  /// configuration references it.
  IosAppConfig? loadFrom(String appDir, {String configuration = 'Debug'}) {
    final legacy = p.join(appDir, 'Configuration', 'Config.xcconfig');
    final legacyFile = files.file(legacy);
    final reader = PbxProjectReader(files, p.context);
    final path = reader.findPbxprojIn(appDir);
    final project = path == null ? null : reader.parseFile(path);
    final target = project?.applicationTarget;
    if (project == null || target == null) {
      return legacyFile.existsSync()
          ? IosAppConfig.fromSettings(
              IosAppConfig.parseSettings(legacyFile.readAsStringSync()),
              configuration: configuration,
            )
          : null;
    }
    final layers = project.configurationLayers(
      target,
      preferredConfiguration: configuration,
    );
    final resolved = layers.last.name ?? layers.first.name ?? configuration;
    final projectDir = project.projectDirectory;
    var values = <String, String>{
      'CONFIGURATION': resolved,
      'SRCROOT': projectDir,
      'PROJECT_DIR': projectDir,
      'SOURCE_ROOT': projectDir,
      'PROJECT_NAME': p.basenameWithoutExtension(p.dirname(path!)),
      'TARGET_NAME': ?target.string('name'),
    };
    final legacyReferenced = layers.any(
      (layer) => layer.xcconfig != null && p.equals(layer.xcconfig!, legacy),
    );
    if (!legacyReferenced && legacyFile.existsSync()) {
      values = IosAppConfig.parseSettings(
        legacyFile.readAsStringSync(),
        values,
      );
    }
    for (final layer in layers) {
      final xcconfig = layer.xcconfig;
      if (xcconfig != null && files.file(xcconfig).existsSync()) {
        values = IosAppConfig.parseSettings(
          files.file(xcconfig).readAsStringSync(),
          values,
        );
      }
      for (final MapEntry(:key, :value) in layer.settings.entries) {
        final raw = switch (value) {
          final String text => text,
          final List<Object?> list => list.whereType<String>().join(' '),
          _ => null,
        };
        if (raw != null) values[key] = IosAppConfig.inherit(raw, values[key]);
      }
    }
    final targetName = target.string('name');
    if (targetName != null) {
      values.putIfAbsent('PRODUCT_NAME', () => targetName);
    }
    return IosAppConfig.fromSettings(
      values,
      infoPlistBase: projectDir,
      configuration: resolved,
    );
  }

  /// The iOS app project's directory: `<root>/iosApp`, or when there is none,
  /// the single `<root>/<dir>/iosApp` one level down.
  ///
  /// Compose projects commonly keep the app next to the shared module instead
  /// of at the root (`app/iosApp` beside `app/shared`). Missing it silently
  /// dropped the app's bundle id, Info.plist and entitlements, so the app was
  /// signed as `com.example.*` and aborted on its first Info.plist read.
  ///
  /// A directory only counts if it holds an Xcode project, a
  /// `Configuration/Config.xcconfig`, an Info.plist or a Swift source of a
  /// SwiftUI host: xcross itself writes its runner build under
  /// `<root>/iosApp/.build`, which must not shadow the real app. Two nested
  /// candidates are ambiguous and resolve to neither. The SwiftUI host is
  /// discovered here too, so its Swift sources, Info.plist and Xcode project
  /// are always read from the same app.
  String? directory(String root) {
    final direct = files.directory(p.join(root, 'iosApp'));
    if (_isIosApp(direct)) return direct.path;
    final rootDir = files.directory(root);
    if (!rootDir.existsSync()) return null;
    final nested = <String>[];
    for (final entry in rootDir.listSync(followLinks: false)) {
      if (entry is! Directory) continue;
      final name = p.basename(entry.path);
      if (name.startsWith('.') || name == 'build') continue;
      final candidate = files.directory(p.join(entry.path, 'iosApp'));
      if (_isIosApp(candidate)) nested.add(candidate.path);
    }
    return nested.length == 1 ? nested.single : null;
  }

  bool _isIosApp(Directory dir) {
    if (!dir.existsSync()) return false;
    if (files
            .file(p.join(dir.path, 'Configuration', 'Config.xcconfig'))
            .existsSync() ||
        files.file(p.join(dir.path, 'Info.plist')).existsSync() ||
        files.file(p.join(dir.path, 'iosApp', 'Info.plist')).existsSync()) {
      return true;
    }
    return dir
            .listSync(followLinks: false)
            .any(
              (entry) =>
                  entry is Directory && entry.path.endsWith('.xcodeproj'),
            ) ||
        containsSwiftHostSource(files, dir.path);
  }
}
