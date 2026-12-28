// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:typed_data';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/apple/app_resource_compiler.dart';
import 'package:xcross/src/shared/apple/bundle/bundle_pkg_info.dart';
import 'package:xcross/src/shared/apple/entitlements/entitlements_resolver.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_contributor.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_storyboards.dart';
import 'package:xcross/src/shared/errors/errors.dart';

/// The source plist of an app whose project has none: portrait, the system
/// launch screen. The scene manifest comes from [InfoPlistContext.scene].
@internal
const InfoPlistDict kFallbackPlist = {
  'UILaunchScreen': <String, Object?>{},
  'UISupportedInterfaceOrientations': ['UIInterfaceOrientationPortrait'],
};

/// Builds an app's Info.plist the way Xcode's ProcessInfoPlistFile step
/// does, on a dict, for every front end.
///
/// Steps, in order: front-end defaults under the source (1), source
/// sanitizing (2), `$(VAR)` expansion (3), front-end extras (4), versions
/// (5), overwritten keys (6), keys added when missing (7), compiled
/// resources (8), storyboard policy (9), default launch screen (10), scene
/// manifest (11), ObjC class names (12) and serialization (13).
@internal
final class InfoPlistPipeline {
  InfoPlistPipeline({required this.fileSystem, required this.paths});

  final HostFileSystemInterface fileSystem;
  final p.Context paths;

  /// Steps 1 to 7: the plist before resources are compiled. [source] null
  /// means the project has no Info.plist.
  InfoPlistDict resolve({
    required Map<Object?, Object?>? source,
    required InfoPlistContext context,
    required InfoPlistContributor contributor,
    InfoPlistDict fallback = kFallbackPlist,
  }) {
    // 1 + 2
    final sanitized = contributor.sanitizeSource(
      safeMap(source ?? fallback, 'Info.plist'),
      context,
    );
    final plist = <String, Object?>{
      ...safeMap(contributor.defaults(context), 'defaults'),
    };
    // 3: the source is expanded, front-end keys are taken verbatim.
    for (final MapEntry(:key, :value) in sanitized.entries) {
      plist[key] = expandValue(value, context.expand);
    }
    // 4
    plist.addAll(safeMap(contributor.extras(context), 'extras'));
    contributor.merge(plist, context);
    // 5
    if (context.forceMarketingVersion ||
        plist['CFBundleShortVersionString'] == null) {
      plist['CFBundleShortVersionString'] = context.marketingVersion;
    }
    if (context.forceBundleVersion || plist['CFBundleVersion'] == null) {
      plist['CFBundleVersion'] = context.bundleVersion;
    }
    // 6
    plist
      ..['CFBundleExecutable'] = context.executableName
      ..['CFBundleIdentifier'] = context.bundleId
      ..['CFBundlePackageType'] = 'APPL'
      ..['MinimumOSVersion'] = context.minimumOsVersion
      ..addAll(safeMap(context.platformKeys, 'platform keys'));
    // 7
    plist.putIfAbsent('LSRequiresIPhoneOS', () => true);
    if (context.requireArm64DeviceCapability) {
      plist.putIfAbsent('UIRequiredDeviceCapabilities', () => ['arm64']);
    }
    if (context.deviceFamilies case final List<int> families
        when families.isNotEmpty) {
      plist['UIDeviceFamily'] = [...families];
    } else {
      plist['UIDeviceFamily'] = _normalizedFamilies(plist['UIDeviceFamily']);
    }
    plist
      ..putIfAbsent('CFBundleName', () => context.productName)
      ..putIfAbsent('CFBundleInfoDictionaryVersion', () => '6.0')
      ..putIfAbsent(
        'CFBundleDevelopmentRegion',
        () => context.developmentRegion,
      );
    return plist;
  }

  /// Steps 8 to 12 on [plist], in place: [resources] from
  /// [AppResourceCompiler.compileResources], the storyboard probe in
  /// [bundleDir] (skipped when null), the default launch screen, the scene
  /// manifest and ObjC class names.
  InfoPlistDict finish(
    InfoPlistDict plist, {
    required InfoPlistContext context,
    AppResourceResult? resources,
    String? bundleDir,
    void Function(String key, String name)? onRemovedStoryboard,
  }) {
    if (resources != null) applyResources(plist, resources);
    if (bundleDir != null) {
      InfoPlistStoryboards(
        fileSystem,
        paths,
      ).stripUnsatisfiable(plist, bundleDir, onRemoved: onRemovedStoryboard);
    }
    addDefaultLaunchScreen(plist);
    if (context.scene case final ScenePolicy scene) {
      plist['UIApplicationSceneManifest'] = sceneManifest(
        plist['UIApplicationSceneManifest'],
        scene,
      );
    }
    if (context.normalizeObjCClassNames) {
      normalizeObjCClassNames(plist);
    }
    return plist;
  }

  /// [resolve] then [finish], for callers without resources to compile.
  InfoPlistDict build({
    required Map<Object?, Object?>? source,
    required InfoPlistContext context,
    required InfoPlistContributor contributor,
    InfoPlistDict fallback = kFallbackPlist,
    AppResourceResult? resources,
    String? bundleDir,
    void Function(String key, String name)? onRemovedStoryboard,
  }) => finish(
    resolve(
      source: source,
      context: context,
      contributor: contributor,
      fallback: fallback,
    ),
    context: context,
    resources: resources,
    bundleDir: bundleDir,
    onRemovedStoryboard: onRemovedStoryboard,
  );

  /// Step 13: writes `Info.plist` and `PkgInfo` (from the same dict) into
  /// [bundleDir] and returns the serialized plist.
  Future<String> write(InfoPlistDict plist, String bundleDir) async {
    final xml = serialize(plist);
    await fileSystem
        .file(paths.join(bundleDir, 'Info.plist'))
        .writeAsString(xml);
    await fileSystem
        .file(paths.join(bundleDir, BundlePkgInfo.fileName))
        .writeAsString(BundlePkgInfo.contentsForDict(plist));
    return xml;
  }

  /// The XML property list of [plist].
  static String serialize(InfoPlistDict plist) =>
      PropertyListSerialization.stringWithPropertyList(plist);

  /// Parses an XML property list whose root must be a dict.
  static InfoPlistDict parse(String xml, {String source = 'Info.plist'}) {
    final object = PropertyListSerialization.propertyListWithString(xml);
    if (object is! Map) {
      throw XcrossError('$source root must be a dictionary');
    }
    return safeMap(object.cast<Object?, Object?>(), source);
  }

  /// Parses an XML or binary property list's bytes whose root must be a dict.
  static InfoPlistDict parseBytes(
    Uint8List bytes, {
    String source = 'Info.plist',
  }) {
    final object = EntitlementsResolver.parsePlist(bytes);
    if (object is! Map) {
      throw XcrossError('$source root must be a dictionary');
    }
    return safeMap(object.cast<Object?, Object?>(), source);
  }

  /// Step 8: staged icons replace the plist's, the accent color is set,
  /// and a translated launch storyboard replaces `UILaunchStoryboardName*`
  /// (unless a `UILaunchScreen` is declared, which then wins).
  static void applyResources(InfoPlistDict plist, AppResourceResult result) {
    if (result.icons case final icons?) {
      plist
        ..remove('CFBundleIcons')
        ..remove('CFBundleIcons~ipad')
        ..['CFBundleIcons'] = safeMap(icons.cfBundleIcons, 'CFBundleIcons');
      if (icons.cfBundleIconsIpad case final ipad?) {
        plist['CFBundleIcons~ipad'] = safeMap(ipad, 'CFBundleIcons~ipad');
      }
    }
    if (result.accentColorName case final accent?) {
      plist['NSAccentColorName'] = accent;
    }
    if (result.uiLaunchScreen case final screen?) {
      final hasScreen = plist.keys.any(_isLaunchScreenKey);
      final replaced = <String, Object?>{};
      var inserted = false;
      for (final MapEntry(:key, :value) in plist.entries) {
        if (!_isLaunchStoryboardKey(key)) {
          replaced[key] = value;
        } else if (!hasScreen && !inserted) {
          inserted = true;
          replaced['UILaunchScreen'] = safeMap(screen, 'UILaunchScreen');
        }
      }
      plist
        ..clear()
        ..addAll(replaced);
    }
  }

  /// Step 10: the system launch screen when [plist] declares none.
  static void addDefaultLaunchScreen(InfoPlistDict plist) {
    final declared = plist.keys.any(
      (key) => _isLaunchScreenKey(key) || _isLaunchStoryboardKey(key),
    );
    if (!declared) plist['UILaunchScreen'] = <String, Object?>{};
  }

  static bool _isLaunchScreenKey(String key) =>
      key == 'UILaunchScreen' || key.startsWith('UILaunchScreen~');

  static bool _isLaunchStoryboardKey(String key) =>
      key == 'UILaunchStoryboardName' ||
      key.startsWith('UILaunchStoryboardName~');

  /// Step 11: the `UIApplicationSceneManifest` [scene] guarantees, from the
  /// [existing] value. A malformed (non-dict) manifest is replaced.
  ///
  /// iOS 27 traps apps that do not adopt the UIKit scene lifecycle (TN3187),
  /// and scenes only activate when Info.plist declares this manifest.
  static InfoPlistDict sceneManifest(Object? existing, ScenePolicy scene) {
    final manifest = <String, Object?>{
      if (existing is Map)
        for (final MapEntry(:key, :value) in existing.entries) '$key': value,
    };
    final role = [
      <String, Object?>{
        'UISceneClassName': 'UIWindowScene',
        'UISceneConfigurationName': scene.configurationName,
        'UISceneDelegateClassName': scene.delegateClass,
        'UISceneStoryboardFile': ?scene.storyboard,
      },
    ];
    switch (scene.mode) {
      case SceneManifestMode.insertRole:
        final configurations = manifest['UISceneConfigurations'];
        manifest
          ..putIfAbsent('UIApplicationSupportsMultipleScenes', () => false)
          ..['UISceneConfigurations'] = <String, Object?>{
            if (configurations is Map)
              for (final MapEntry(:key, :value) in configurations.entries)
                '$key': value,
            'UIWindowSceneSessionRoleApplication': role,
          };
      case SceneManifestMode.replaceConfigurations:
        final multiple = manifest['UIApplicationSupportsMultipleScenes'];
        manifest
          ..['UIApplicationSupportsMultipleScenes'] =
              multiple is bool && multiple
          ..['UISceneConfigurations'] = <String, Object?>{
            'UIWindowSceneSessionRoleApplication': role,
          };
    }
    return manifest;
  }

  static const _objcClassKeys = {
    'UISceneDelegateClassName',
    'NSPrincipalClass',
  };

  /// Step 12: drops the Swift module prefix (`Runner.SceneDelegate`) of
  /// `UISceneDelegateClassName` and `NSPrincipalClass` at any depth, in
  /// place. Generated runners register their classes without one, so a
  /// prefixed name fails `NSClassFromString`.
  static void normalizeObjCClassNames(Map<String, Object?> dict) {
    for (final key in dict.keys.toList()) {
      final value = dict[key];
      if (_objcClassKeys.contains(key) && value is String) {
        dict[key] = value.substring(value.lastIndexOf('.') + 1);
      } else if (value is Map<String, Object?>) {
        normalizeObjCClassNames(value);
      } else if (value is List<Object?>) {
        for (final item in value) {
          if (item is Map<String, Object?>) normalizeObjCClassNames(item);
        }
      }
    }
  }

  /// [value] with every string expanded by [expand], recursively.
  static Object? expandValue(Object? value, InfoPlistExpander expand) =>
      switch (value) {
        final String text => expand(text),
        final List<Object?> list => [
          for (final item in list) expandValue(item, expand),
        ],
        final Map<String, Object?> map => <String, Object?>{
          for (final MapEntry(:key, :value) in map.entries)
            key: expandValue(value, expand),
        },
        _ => value,
      };

  /// `UIDeviceFamily` as ints (a template may write strings), iPhone only
  /// when missing or empty.
  static List<int> _normalizedFamilies(Object? value) {
    final families = [
      if (value is List)
        for (final item in value)
          ?(item is int ? item : int.tryParse('$item'.trim())),
    ];
    return families.isEmpty ? const [1] : families;
  }

  /// [map] as a plist dict of known value types, nested dicts typed as
  /// `Map<String, Object?>`. Throws [XcrossError] on anything the plist
  /// serializer cannot write.
  static InfoPlistDict safeMap(Map<Object?, Object?> map, String source) {
    final result = <String, Object?>{};
    for (final MapEntry(:key, :value) in map.entries) {
      if (key is! String || key.isEmpty) {
        throw XcrossError('Unsafe $source key: $key');
      }
      result[key] = safeValue(value, '$source.$key');
    }
    return result;
  }

  /// [value] if the plist serializer can write it (dates and data
  /// included), with lists and dicts copied and checked recursively.
  static Object? safeValue(Object? value, String path) => switch (value) {
    null ||
    String() ||
    int() ||
    double() ||
    bool() ||
    Float32() ||
    DateTime() ||
    ByteData() => value,
    final List<Object?> list => [
      for (final item in list) safeValue(item, path),
    ],
    final Map<Object?, Object?> map => safeMap(map, path),
    _ => throw XcrossError('Unsafe plist value at $path: ${value.runtimeType}'),
  };
}
