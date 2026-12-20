// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_parser.dart';

/// Product type classification of a `PBXNativeTarget`.
@internal
enum PbxProductType {
  application,
  framework,
  staticLibrary,
  dynamicLibrary,
  bundle,
  appExtension,
  unitTest,
  uiTest,
  other,
}

/// Project or target settings in Xcode's build configuration order.
@internal
@immutable
final class PbxConfigurationLayer {
  const PbxConfigurationLayer({
    required this.name,
    required this.xcconfig,
    required this.settings,
  });

  final String? name;
  final String? xcconfig;
  final Map<String, Object?> settings;
}

/// A parsed `PBXContainerItemProxy` used by local and cross-project target
/// dependencies or product proxies.
@internal
@immutable
final class PbxContainerItemProxy {
  const PbxContainerItemProxy({
    required this.id,
    required this.isLocal,
    this.containerPortalId,
    this.containerProjectPath,
    this.proxyType,
    this.remoteGlobalId,
    this.remoteInfo,
  });

  final String id;
  final String? containerPortalId;

  /// Resolved path to the referenced `.xcodeproj` when this proxy crosses into
  /// another project, or null for local project proxies.
  final String? containerProjectPath;
  final String? proxyType;
  final String? remoteGlobalId;
  final String? remoteInfo;

  /// Whether this proxy resolves within the enclosing project.
  final bool isLocal;
}

/// A parsed `PBXTargetDependency` edge from one target to another.
@internal
@immutable
final class PbxTargetDependency {
  const PbxTargetDependency({
    required this.id,
    this.targetId,
    this.name,
    this.proxy,
    this.productRefId,
  });

  final String id;

  /// Local target object id when this dependency targets a target in the same
  /// `PbxProject`, or null for cross-project / SwiftPM-only entries.
  final String? targetId;
  final String? name;
  final PbxContainerItemProxy? proxy;
  final String? productRefId;

  bool get isLocal => targetId != null;
  bool get isCrossProject => proxy != null && !proxy!.isLocal;
}

/// Classification of an entry in a target's `PBXFrameworksBuildPhase`.
@internal
enum PbxFrameworkKind {
  systemFramework,
  systemLibrary,
  projectTarget,
  crossProjectTarget,
  framework,
  xcframework,
  staticLibrary,
  dynamicLibrary,
  swiftPackageProduct,
  other,
}

/// One entry in a target's `PBXFrameworksBuildPhase`.
@internal
@immutable
final class PbxFrameworkReference {
  const PbxFrameworkReference({
    required this.buildFileId,
    required this.name,
    required this.linkName,
    required this.kind,
    this.fileRefId,
    this.productRefId,
    this.resolvedPath,
    this.linkedTargetId,
    this.crossProjectProxy,
    this.isWeak = false,
  });

  final String buildFileId;
  final String? fileRefId;
  final String? productRefId;

  /// File or product name (for example `UIKit.framework` or `libz.tbd`).
  final String name;

  /// Linker name stripped of `.framework`/`.xcframework` or `lib` + `.a`/`.tbd`/`.dylib`.
  final String linkName;
  final PbxFrameworkKind kind;
  final String? resolvedPath;
  final String? linkedTargetId;
  final PbxContainerItemProxy? crossProjectProxy;
  final bool isWeak;
}

/// Well-known destination subfolders for `PBXCopyFilesBuildPhase`.
@internal
enum PbxCopyDestination {
  absolutePath,
  wrapper,
  executables,
  resources,
  frameworks,
  sharedFrameworks,
  sharedSupport,
  plugIns,
  productsDirectory,
  other,
}

/// One file or embedded product entry inside a `PBXCopyFilesBuildPhase`.
@internal
@immutable
final class PbxCopyFileEntry {
  const PbxCopyFileEntry({
    required this.buildFileId,
    this.fileRefId,
    this.resolvedPath,
    this.name,
    this.codeSignOnCopy = false,
    this.removeHeadersOnCopy = false,
    this.linkedTargetId,
    this.crossProjectProxy,
  });

  final String buildFileId;
  final String? fileRefId;
  final String? resolvedPath;
  final String? name;
  final bool codeSignOnCopy;
  final bool removeHeadersOnCopy;
  final String? linkedTargetId;
  final PbxContainerItemProxy? crossProjectProxy;
}

/// A parsed `PBXCopyFilesBuildPhase`.
@internal
@immutable
final class PbxCopyFilesPhase {
  const PbxCopyFilesPhase({
    required this.id,
    required this.dstSubfolderSpec,
    required this.destination,
    required this.dstPath,
    required this.runOnlyForDeploymentPostprocessing,
    required this.files,
    this.name,
  });

  final String id;
  final String? name;
  final int dstSubfolderSpec;
  final PbxCopyDestination destination;
  final String dstPath;
  final bool runOnlyForDeploymentPostprocessing;
  final List<PbxCopyFileEntry> files;
}

/// Visibility role of a header in `PBXHeadersBuildPhase`.
@internal
enum PbxHeaderRole { public, private, project }

/// One header entry in a target's `PBXHeadersBuildPhase`.
@internal
@immutable
final class PbxHeaderFile {
  const PbxHeaderFile({
    required this.buildFileId,
    required this.resolvedPath,
    required this.role,
    this.fileRefId,
  });

  final String buildFileId;
  final String? fileRefId;
  final String resolvedPath;
  final PbxHeaderRole role;
}

/// A parsed `PBXShellScriptBuildPhase`.
@internal
@immutable
final class PbxShellScriptPhase {
  const PbxShellScriptPhase({
    required this.id,
    required this.shellPath,
    required this.shellScript,
    required this.inputPaths,
    required this.outputPaths,
    required this.inputFileListPaths,
    required this.outputFileListPaths,
    required this.runOnlyForDeploymentPostprocessing,
    required this.alwaysOutOfDate,
    this.name,
  });

  final String id;
  final String? name;
  final String shellPath;
  final String shellScript;
  final List<String> inputPaths;
  final List<String> outputPaths;
  final List<String> inputFileListPaths;
  final List<String> outputFileListPaths;
  final bool runOnlyForDeploymentPostprocessing;
  final bool alwaysOutOfDate;
}

/// A parsed `XCRemoteSwiftPackageReference` in `project.pbxproj`.
@internal
@immutable
final class PbxRemoteSwiftPackage {
  const PbxRemoteSwiftPackage({
    required this.id,
    required this.repositoryUrl,
    required this.requirementKind,
    required this.requirement,
  });

  final String id;
  final String repositoryUrl;
  final String requirementKind;
  final Map<String, String> requirement;
}

/// A parsed `XCLocalSwiftPackageReference` in `project.pbxproj`.
@internal
@immutable
final class PbxLocalSwiftPackage {
  const PbxLocalSwiftPackage({
    required this.id,
    required this.relativePath,
    required this.resolvedPath,
  });

  final String id;
  final String relativePath;
  final String resolvedPath;
}

/// A parsed `XCSwiftPackageProductDependency` on a target.
@internal
@immutable
final class PbxSwiftPackageProductDependency {
  const PbxSwiftPackageProductDependency({
    required this.id,
    required this.productName,
    this.packageReferenceId,
    this.remotePackage,
    this.localPackage,
  });

  final String id;
  final String productName;
  final String? packageReferenceId;
  final PbxRemoteSwiftPackage? remotePackage;
  final PbxLocalSwiftPackage? localPackage;

  /// Whether this dependency names an Xcode/SwiftPM build tool plugin (`plugin:...`).
  bool get isPlugin => productName.startsWith('plugin:');
}

/// One object in the `objects = { ... }` map of a `project.pbxproj` file.
///
/// Values are kept in the loosely-typed shape the OpenStep-ish plist uses:
/// a bare/quoted string, a `List<Object?>` for `( ... )`, or a nested
/// [PbxObject]-style `Map<String, Object?>` for `{ ... }`.
@internal
@immutable
final class PbxObject {
  const PbxObject(this.id, this.fields);

  /// The 24-hex-digit object id this object is keyed by.
  final String id;
  final Map<String, Object?> fields;

  String? get isa => string('isa');

  /// [key] as a string, or null when absent or not a scalar.
  String? string(String key) {
    final value = fields[key];
    return value is String ? value : null;
  }

  /// [key] as a list of strings, tolerating a single scalar.
  List<String> stringList(String key) {
    final value = fields[key];
    if (value is String) return [value];
    if (value is! List) return const [];
    return value.whereType<String>().toList();
  }

  /// [key] as a nested map (e.g. `buildSettings`).
  Map<String, Object?> map(String key) {
    final value = fields[key];
    return value is Map<String, Object?> ? value : const {};
  }
}

/// A parsed `project.pbxproj`: the flat object graph plus lookup helpers.
///
/// This is a real (small) parser rather than a pile of regexes because app
/// extensions make the file genuinely graph-shaped: resolving one target's
/// bundle id, sources, and resources means walking
/// `PBXNativeTarget` → `XCConfigurationList` → `XCBuildConfiguration` and
/// `PBXNativeTarget` → `PBXSourcesBuildPhase` → `PBXBuildFile` → `PBXFileReference`
/// → `PBXGroup` parents (for the on-disk path).
@internal
@immutable
final class PbxProject {
  const PbxProject(this.objects, this.rootObjectId, this.projectDirectory);

  /// Parse pbxproj [contents]. Throws [FormatException] on malformed input.
  factory PbxProject.parse(
    String contents, {
    required String projectDirectory,
  }) {
    final root = PbxParser(contents).parseArchive();
    final rawObjects = root['objects'];
    final objects = <String, PbxObject>{};
    if (rawObjects is Map<String, Object?>) {
      for (final entry in rawObjects.entries) {
        final value = entry.value;
        if (value is Map<String, Object?>) {
          objects[entry.key] = PbxObject(entry.key, value);
        }
      }
    }
    final rootObject = root['rootObject'];
    return PbxProject(
      objects,
      rootObject is String ? rootObject : null,
      projectDirectory,
    );
  }

  /// Whether [path] is a source file compiled by an iOS target.
  static bool isTargetSource(String path) =>
      _sourceExtensions.contains(p.extension(path).toLowerCase());

  /// Whether [path] is conservatively safe to copy as a target resource.
  static bool isTargetResource(String path) {
    final extension = p.extension(path).toLowerCase();
    return !isTargetSource(path) && !_nonResourceExtensions.contains(extension);
  }

  final Map<String, PbxObject> objects;

  /// Id of the `PBXProject` object (`rootObject` at the archive top level).
  final String? rootObjectId;

  /// Directory holding the `.xcodeproj`, i.e. the project's `ios/` dir.
  /// `PBXFileReference` paths are resolved relative to this (SOURCE_ROOT).
  final String projectDirectory;

  PbxObject? object(String? id) => id == null ? null : objects[id];

  /// Every object whose `isa` equals [isa].
  Iterable<PbxObject> byIsa(String isa) =>
      objects.values.where((object) => object.isa == isa);

  /// Classifies a raw Xcode `productType` string (such as
  /// `com.apple.product-type.application`) into [PbxProductType].
  static PbxProductType classifyProductType(String? productType) {
    if (productType == null || productType.isEmpty) {
      return PbxProductType.other;
    }
    return switch (productType) {
      'com.apple.product-type.application' => PbxProductType.application,
      'com.apple.product-type.framework' ||
      'com.apple.product-type.framework.static' => PbxProductType.framework,
      'com.apple.product-type.library.static' => PbxProductType.staticLibrary,
      'com.apple.product-type.library.dynamic' => PbxProductType.dynamicLibrary,
      'com.apple.product-type.bundle' => PbxProductType.bundle,
      'com.apple.product-type.app-extension' ||
      'com.apple.product-type.tv-app-extension' ||
      'com.apple.product-type.watchkit2-extension' ||
      'com.apple.product-type.extensionkit-extension' =>
        PbxProductType.appExtension,
      'com.apple.product-type.bundle.unit-test' => PbxProductType.unitTest,
      'com.apple.product-type.bundle.ui-testing' => PbxProductType.uiTest,
      _ when productType.startsWith('com.apple.product-type.app-extension.') =>
        PbxProductType.appExtension,
      _ => PbxProductType.other,
    };
  }

  /// Every `PBXNativeTarget` in the project.
  Iterable<PbxObject> get nativeTargets => byIsa('PBXNativeTarget');

  /// All `PBXNativeTarget` objects in declared `PBXProject.targets` order,
  /// followed by any orphan native targets.
  List<PbxObject> get allNativeTargets {
    final seen = <String>{};
    final result = <PbxObject>[];
    final root = object(rootObjectId);
    if (root?.isa == 'PBXProject') {
      for (final id in root!.stringList('targets')) {
        final target = object(id);
        if (target?.isa == 'PBXNativeTarget' && seen.add(target!.id)) {
          result.add(target);
        }
      }
    }
    for (final target in nativeTargets) {
      if (seen.add(target.id)) result.add(target);
    }
    return result;
  }

  /// Product type classification of [target].
  PbxProductType productTypeOf(PbxObject target) =>
      classifyProductType(target.string('productType'));

  /// Looks up a target (`PBXNativeTarget`, `PBXAggregateTarget`, or
  /// `PBXLegacyTarget`) by its object [id].
  PbxObject? targetById(String id) {
    final candidate = object(id);
    if (candidate == null) return null;
    return switch (candidate.isa) {
      'PBXNativeTarget' ||
      'PBXAggregateTarget' ||
      'PBXLegacyTarget' => candidate,
      _ => null,
    };
  }

  /// Looks up a target by its `name` (or fallback `productName`).
  PbxObject? targetByName(String name) {
    for (final target in allNativeTargets) {
      if (target.string('name') == name) return target;
    }
    for (final candidate in objects.values) {
      final isa = candidate.isa;
      if ((isa == 'PBXAggregateTarget' || isa == 'PBXLegacyTarget') &&
          candidate.string('name') == name) {
        return candidate;
      }
    }
    for (final target in allNativeTargets) {
      if (target.string('productName') == name) return target;
    }
    return null;
  }

  /// Every `PBXNativeTarget` whose classified product type equals [type].
  List<PbxObject> targetsOfType(PbxProductType type) => [
    for (final target in allNativeTargets)
      if (productTypeOf(target) == type) target,
  ];

  /// The first native target that produces an application bundle.
  PbxObject? get applicationTarget {
    for (final target in allNativeTargets) {
      if (productTypeOf(target) == PbxProductType.application) {
        return target;
      }
    }
    return null;
  }

  /// Direct `PBXTargetDependency` entries declared on [targetId].
  List<PbxTargetDependency> targetDependencies(
    String targetId, {
    p.Context? paths,
  }) {
    final target = targetById(targetId);
    if (target == null) return const [];
    final result = <PbxTargetDependency>[];
    for (final depId in target.stringList('dependencies')) {
      final dep = object(depId);
      if (dep?.isa != 'PBXTargetDependency') continue;
      final proxy = _parseContainerProxy(
        dep!.string('targetProxy'),
        paths: paths,
      );
      var localTargetId = dep.string('target');
      if (localTargetId == null && proxy != null && proxy.isLocal) {
        localTargetId = proxy.remoteGlobalId;
      }
      final localTarget = localTargetId == null
          ? null
          : targetById(localTargetId);
      result.add(
        PbxTargetDependency(
          id: dep.id,
          targetId: localTargetId,
          name:
              dep.string('name') ??
              proxy?.remoteInfo ??
              localTarget?.string('name'),
          proxy: proxy,
          productRefId: dep.string('productRef'),
        ),
      );
    }
    return result;
  }

  /// Returns local target IDs in topological build order (dependencies before
  /// dependents), ending with [rootTargetId].
  ///
  /// Cross-project proxies are not traversed because they belong to external
  /// `.xcodeproj` containers. Throws [ArgumentError] if [rootTargetId] is
  /// unknown and [FormatException] when a target dependency cycle is detected.
  List<String> topologicalBuildOrder(String rootTargetId) {
    if (targetById(rootTargetId) == null) {
      throw ArgumentError.value(
        rootTargetId,
        'rootTargetId',
        'Unknown target id in project',
      );
    }
    final order = <String>[];
    final visiting = <String>{};
    final visited = <String>{};

    void visit(String id) {
      if (visited.contains(id)) return;
      if (!visiting.add(id)) {
        final label = targetById(id)?.string('name') ?? id;
        throw FormatException(
          'Target dependency cycle detected at $label ($id)',
        );
      }
      for (final dep in targetDependencies(id)) {
        final depId = dep.targetId;
        if (depId != null && targetById(depId) != null) {
          visit(depId);
        }
      }
      visiting.remove(id);
      visited.add(id);
      order.add(id);
    }

    visit(rootTargetId);
    return order;
  }

  /// The effective `buildSettings` of [target] for the build configuration
  /// named [preferredConfiguration] (usually `Debug`/`Release`/`Profile` or a
  /// flavored `Release-prod`).
  ///
  /// Evaluates conditional build settings (`[sdk=...]`, `[config=...]`,
  /// `[arch=...]`) when matching qualifiers apply. Project settings layer under
  /// target settings, substituting `$(inherited)` / `${inherited}` with the
  /// project value.
  Map<String, Object?> buildSettings(
    PbxObject target, {
    String preferredConfiguration = 'Debug',
    String? sdk,
    String? arch,
  }) {
    final targetConfig = _configuration(
      target.string('buildConfigurationList'),
      preferredConfiguration,
    );
    final effectiveConfig =
        targetConfig?.string('name') ?? preferredConfiguration;
    final root = object(rootObjectId);
    final projectConfig = root?.isa == 'PBXProject'
        ? _configuration(
            root!.string('buildConfigurationList'),
            // Same name as the selected target configuration, as Xcode does.
            effectiveConfig,
          )
        : null;
    final projectSettings = _evaluateConditionalSettings(
      projectConfig?.map('buildSettings') ?? const {},
      configuration: effectiveConfig,
      sdk: sdk,
      arch: arch,
    );
    final targetSettings = _evaluateConditionalSettings(
      targetConfig?.map('buildSettings') ?? const {},
      configuration: effectiveConfig,
      sdk: sdk,
      arch: arch,
    );
    final merged = <String, Object?>{...projectSettings};
    for (final entry in targetSettings.entries) {
      merged[entry.key] = _substituteInheritedValue(
        entry.value,
        projectSettings[entry.key],
      );
    }
    return merged;
  }

  /// Whether [target] enables Xcode's synthesized `Info.plist`
  /// (`GENERATE_INFOPLIST_FILE = YES`) for [configuration].
  bool generatesInfoPlist(
    PbxObject target, {
    String configuration = 'Debug',
    String? sdk,
    String? arch,
  }) {
    final raw = buildSetting(
      target,
      'GENERATE_INFOPLIST_FILE',
      configuration: configuration,
      sdk: sdk,
      arch: arch,
    );
    return _isTruthyBuildSetting(raw);
  }

  /// Extracts `INFOPLIST_KEY_*` build settings for [target] in [configuration],
  /// keyed by the stripped Info.plist key name (for example `CFBundleDisplayName`
  /// or `UIApplicationSceneManifest_Generation`).
  Map<String, String> infoPlistKeySettings(
    PbxObject target, {
    String configuration = 'Debug',
    String? sdk,
    String? arch,
    bool expand = true,
  }) {
    final settings = buildSettings(
      target,
      preferredConfiguration: configuration,
      sdk: sdk,
      arch: arch,
    );
    final variables = expand
        ? _expansionVariables(
            target,
            settings: settings,
            configuration: configuration,
          )
        : const <String, String>{};
    final result = <String, String>{};
    for (final entry in settings.entries) {
      if (!entry.key.startsWith('INFOPLIST_KEY_')) continue;
      final plistKey = entry.key.substring('INFOPLIST_KEY_'.length);
      if (plistKey.isEmpty) continue;
      final raw = switch (entry.value) {
        final String s => s,
        final List<Object?> list => list.whereType<String>().join(' '),
        _ => null,
      };
      if (raw == null) continue;
      result[plistKey] = expand
          ? expandBuildSettings(raw, variables, preserveUnknown: true)
          : raw;
    }
    return result;
  }

  /// Converts `INFOPLIST_KEY_*` build settings of [target] into typed
  /// `Info.plist` dictionary entries (converting `YES`/`NO` booleans,
  /// whitespace-delimited orientation arrays, and `*_Generation` flags).
  Map<String, Object?> infoPlistEntries(
    PbxObject target, {
    String configuration = 'Debug',
    String? sdk,
    String? arch,
    bool expand = true,
  }) {
    final rawKeys = infoPlistKeySettings(
      target,
      configuration: configuration,
      sdk: sdk,
      arch: arch,
      expand: expand,
    );
    final plist = <String, Object?>{};
    for (final entry in rawKeys.entries) {
      final key = entry.key;
      final value = entry.value;
      switch (key) {
        case 'UISupportedInterfaceOrientations_iPhone' ||
            'UISupportedInterfaceOrientations':
          plist['UISupportedInterfaceOrientations'] = _splitWhitespace(value);
        case 'UISupportedInterfaceOrientations_iPad':
          plist['UISupportedInterfaceOrientations~ipad'] = _splitWhitespace(
            value,
          );
        case 'UILaunchScreen_Generation':
          if (_isTruthyBuildSetting(value)) {
            plist.putIfAbsent('UILaunchScreen', () => <String, Object?>{});
          }
        case 'UIApplicationSceneManifest_Generation':
          if (_isTruthyBuildSetting(value)) {
            plist.putIfAbsent(
              'UIApplicationSceneManifest',
              () => <String, Object?>{
                'UIApplicationSupportsMultipleScenes': false,
              },
            );
          }
        default:
          plist[key] = _parseInfoPlistKeyValue(value);
      }
    }
    return plist;
  }

  /// The Xcode configuration name `flutter build ios` uses for [base]
  /// (`Debug`/`Profile`/`Release`) and [flavor]: `<base>-<flavor>` when the
  /// project declares it, otherwise [base].
  String configurationName(String base, String? flavor) {
    if (flavor == null || flavor.isEmpty) return base;
    final flavored = '$base-$flavor';
    final declared = byIsa(
      'XCBuildConfiguration',
    ).any((configuration) => configuration.string('name') == flavored);
    return declared ? flavored : base;
  }

  /// The xcconfig files layered by Xcode for [target] in the selected
  /// configuration, in project-then-target order.
  List<String> baseConfigurationPaths(
    PbxObject target, {
    String preferredConfiguration = 'Debug',
    p.Context? paths,
  }) {
    final targetConfig = _configuration(
      target.string('buildConfigurationList'),
      preferredConfiguration,
    );

    final root = object(rootObjectId);
    final projectConfig = root?.isa == 'PBXProject'
        ? _configuration(
            root!.string('buildConfigurationList'),
            targetConfig?.string('name') ?? preferredConfiguration,
          )
        : null;

    final result = <String>[];
    for (final configuration in [projectConfig, targetConfig]) {
      final reference = configuration?.string('baseConfigurationReference');
      final path = resolveFileReference(reference, paths: paths);
      if (path != null) result.add(path);
    }

    return result;
  }

  List<PbxConfigurationLayer> configurationLayers(
    PbxObject target, {
    String preferredConfiguration = 'Debug',
    p.Context? paths,
  }) {
    final targetConfig = _configuration(
      target.string('buildConfigurationList'),
      preferredConfiguration,
    );
    final root = object(rootObjectId);
    final projectConfig = root?.isa == 'PBXProject'
        ? _configuration(
            root!.string('buildConfigurationList'),
            targetConfig?.string('name') ?? preferredConfiguration,
          )
        : null;
    return [
      for (final configuration in [projectConfig, targetConfig])
        PbxConfigurationLayer(
          name: configuration?.string('name'),
          xcconfig: resolveFileReference(
            configuration?.string('baseConfigurationReference'),
            paths: paths,
          ),
          settings: configuration?.map('buildSettings') ?? const {},
        ),
    ];
  }

  /// The `XCBuildConfiguration` named [name] in the list [listId], falling
  /// back to the first configuration that has settings.
  PbxObject? _configuration(String? listId, String name) {
    final list = object(listId);
    if (list == null) return null;
    PbxObject? fallback;
    for (final id in list.stringList('buildConfigurations')) {
      final configuration = object(id);
      if (configuration?.isa != 'XCBuildConfiguration') continue;
      if (configuration!.string('name') == name) return configuration;
      if (configuration.map('buildSettings').isNotEmpty) {
        fallback ??= configuration;
      }
    }
    return fallback;
  }

  /// One build setting of [target] as a string, or null when unset.
  String? buildSetting(
    PbxObject target,
    String key, {
    String configuration = 'Debug',
    String? sdk,
    String? arch,
  }) {
    final value = buildSettings(
      target,
      preferredConfiguration: configuration,
      sdk: sdk,
      arch: arch,
    )[key];
    return value is String ? value : null;
  }

  /// Absolute on-disk paths of the file references in [target]'s build phase
  /// whose `isa` is [phaseIsa] (`PBXSourcesBuildPhase`, `PBXResourcesBuildPhase`).
  ///
  /// Group-relative references are resolved by walking up the `PBXGroup` tree,
  /// so `Share Extension/Base.lproj/MainInterface.storyboard` comes out right.
  List<String> buildPhaseFiles(
    PbxObject target,
    String phaseIsa, {
    String? sdkRoot,
    String? builtProductsDir,
    p.Context? paths,
  }) {
    final pathsList = <String>[];
    for (final phaseId in target.stringList('buildPhases')) {
      final phase = object(phaseId);
      if (phase?.isa != phaseIsa) continue;
      for (final buildFileId in phase!.stringList('files')) {
        final buildFile = object(buildFileId);
        if (buildFile == null) continue;
        final referenceId = buildFile.string('fileRef');
        final reference = object(referenceId);
        if (reference?.isa == 'PBXVariantGroup') {
          for (final childId in reference!.stringList('children')) {
            final resolved = resolveFileReference(
              childId,
              sdkRoot: sdkRoot,
              builtProductsDir: builtProductsDir,
              paths: paths,
            );
            if (resolved != null) pathsList.add(resolved);
          }
          continue;
        }
        final resolved = resolveFileReference(
          referenceId,
          sdkRoot: sdkRoot,
          builtProductsDir: builtProductsDir,
          paths: paths,
        );
        if (resolved != null) pathsList.add(resolved);
      }
    }
    return pathsList;
  }

  /// Compile sources for [targetId], combining `PBXSourcesBuildPhase` and
  /// (when [fileSystem] is supplied) Xcode 16 `PBXFileSystemSynchronizedRootGroup`
  /// source files minus `membershipExceptions`.
  List<String> sourcesForTarget(
    String targetId, {
    HostFileSystemInterface? fileSystem,
    String? sdkRoot,
    String? builtProductsDir,
    p.Context? paths,
  }) => _targetFilesWithSynchronized(
    targetId,
    phaseIsa: 'PBXSourcesBuildPhase',
    includeSynchronized: isTargetSource,
    fileSystem: fileSystem,
    sdkRoot: sdkRoot,
    builtProductsDir: builtProductsDir,
    paths: paths,
  );

  /// Resource paths for [targetId], combining `PBXResourcesBuildPhase`
  /// (expanding `PBXVariantGroup` `.lproj` entries) and (when [fileSystem] is
  /// supplied) synchronized folder resources.
  List<String> resourcesForTarget(
    String targetId, {
    HostFileSystemInterface? fileSystem,
    String? sdkRoot,
    String? builtProductsDir,
    p.Context? paths,
  }) => _targetFilesWithSynchronized(
    targetId,
    phaseIsa: 'PBXResourcesBuildPhase',
    includeSynchronized: isTargetResource,
    fileSystem: fileSystem,
    sdkRoot: sdkRoot,
    builtProductsDir: builtProductsDir,
    paths: paths,
  );

  List<String> _targetFilesWithSynchronized(
    String targetId, {
    required String phaseIsa,
    required bool Function(String path) includeSynchronized,
    HostFileSystemInterface? fileSystem,
    String? sdkRoot,
    String? builtProductsDir,
    p.Context? paths,
  }) {
    final target = targetById(targetId);
    if (target == null) return const [];
    final seen = <String>{};
    final result = <String>[];
    for (final path in buildPhaseFiles(
      target,
      phaseIsa,
      sdkRoot: sdkRoot,
      builtProductsDir: builtProductsDir,
      paths: paths,
    )) {
      if (seen.add(path)) result.add(path);
    }
    if (fileSystem != null) {
      for (final path in synchronizedFiles(
        target,
        fileSystem: fileSystem,
        paths: paths,
      )) {
        if (includeSynchronized(path) && seen.add(path)) result.add(path);
      }
    }
    return result;
  }

  /// Linked frameworks, libraries, project targets, and SwiftPM products in
  /// [targetId]'s `PBXFrameworksBuildPhase`.
  List<PbxFrameworkReference> frameworksForTarget(
    String targetId, {
    String? sdkRoot,
    String? builtProductsDir,
    p.Context? paths,
  }) {
    final target = targetById(targetId);
    if (target == null) return const [];
    final productOwners = _productReferenceToTargetId();
    final result = <PbxFrameworkReference>[];
    for (final phaseId in target.stringList('buildPhases')) {
      final phase = object(phaseId);
      if (phase?.isa != 'PBXFrameworksBuildPhase') continue;
      for (final buildFileId in phase!.stringList('files')) {
        final buildFile = object(buildFileId);
        if (buildFile == null) continue;
        final isWeak = _buildFileAttributes(buildFile).any(
          (attr) =>
              attr.toLowerCase() == 'weak' || attr.toLowerCase() == 'optional',
        );
        final productRefId = buildFile.string('productRef');
        final fileRefId = buildFile.string('fileRef');
        if (fileRefId == null && productRefId != null) {
          final product = object(productRefId);
          final productName = product?.string('productName') ?? productRefId;
          result.add(
            PbxFrameworkReference(
              buildFileId: buildFile.id,
              productRefId: productRefId,
              name: productName,
              linkName: productName,
              kind: PbxFrameworkKind.swiftPackageProduct,
              isWeak: isWeak,
            ),
          );
          continue;
        }
        if (fileRefId == null) continue;
        final reference = object(fileRefId);
        if (reference == null) continue;
        final rawPath = reference.string('path');
        final rawName =
            reference.string('name') ??
            (rawPath == null ? fileRefId : p.posix.basename(rawPath));
        final resolved = resolveFileReference(
          fileRefId,
          sdkRoot: sdkRoot,
          builtProductsDir: builtProductsDir,
          paths: paths,
        );
        final linkedTargetId = productOwners[fileRefId];
        if (linkedTargetId != null) {
          result.add(
            PbxFrameworkReference(
              buildFileId: buildFile.id,
              fileRefId: fileRefId,
              name: rawName,
              linkName: _stripLinkName(rawName),
              kind: PbxFrameworkKind.projectTarget,
              resolvedPath: resolved,
              linkedTargetId: linkedTargetId,
              isWeak: isWeak,
            ),
          );
          continue;
        }
        if (reference.isa == 'PBXReferenceProxy') {
          final proxy = _parseContainerProxy(
            reference.string('remoteRef'),
            paths: paths,
          );
          result.add(
            PbxFrameworkReference(
              buildFileId: buildFile.id,
              fileRefId: fileRefId,
              name: rawName,
              linkName: _stripLinkName(rawName),
              kind: PbxFrameworkKind.crossProjectTarget,
              resolvedPath: resolved,
              crossProjectProxy: proxy,
              isWeak: isWeak,
            ),
          );
          continue;
        }
        final kind = _classifyFramework(reference, rawName, rawPath);
        result.add(
          PbxFrameworkReference(
            buildFileId: buildFile.id,
            fileRefId: fileRefId,
            name: rawName,
            linkName: _stripLinkName(rawName),
            kind: kind,
            resolvedPath: resolved,
            isWeak: isWeak,
          ),
        );
      }
    }
    return result;
  }

  /// `PBXCopyFilesBuildPhase` entries declared on [targetId].
  List<PbxCopyFilesPhase> copyFilesPhasesForTarget(
    String targetId, {
    String? sdkRoot,
    String? builtProductsDir,
    p.Context? paths,
  }) {
    final target = targetById(targetId);
    if (target == null) return const [];
    final productOwners = _productReferenceToTargetId();
    final phases = <PbxCopyFilesPhase>[];
    for (final phaseId in target.stringList('buildPhases')) {
      final phase = object(phaseId);
      if (phase?.isa != 'PBXCopyFilesBuildPhase') continue;
      final spec = int.tryParse(phase!.string('dstSubfolderSpec') ?? '') ?? -1;
      final files = <PbxCopyFileEntry>[];
      for (final buildFileId in phase.stringList('files')) {
        final buildFile = object(buildFileId);
        if (buildFile == null) continue;
        final fileRefId = buildFile.string('fileRef');
        final reference = object(fileRefId);
        final attrs = _buildFileAttributes(buildFile);
        final rawPath = reference?.string('path');
        final name =
            reference?.string('name') ??
            (rawPath == null ? null : p.posix.basename(rawPath));
        final crossProjectProxy = reference?.isa == 'PBXReferenceProxy'
            ? _parseContainerProxy(reference!.string('remoteRef'), paths: paths)
            : null;
        files.add(
          PbxCopyFileEntry(
            buildFileId: buildFile.id,
            fileRefId: fileRefId,
            resolvedPath: resolveFileReference(
              fileRefId,
              sdkRoot: sdkRoot,
              builtProductsDir: builtProductsDir,
              paths: paths,
            ),
            name: name,
            codeSignOnCopy: attrs.any(
              (attr) => attr.toLowerCase() == 'codesignoncopy',
            ),
            removeHeadersOnCopy: attrs.any(
              (attr) => attr.toLowerCase() == 'removeheadersoncopy',
            ),
            linkedTargetId: fileRefId == null ? null : productOwners[fileRefId],
            crossProjectProxy: crossProjectProxy,
          ),
        );
      }
      phases.add(
        PbxCopyFilesPhase(
          id: phase.id,
          name: phase.string('name'),
          dstSubfolderSpec: spec,
          destination: _classifyCopyDestination(spec),
          dstPath: phase.string('dstPath') ?? '',
          runOnlyForDeploymentPostprocessing:
              phase.string('runOnlyForDeploymentPostprocessing') == '1',
          files: files,
        ),
      );
    }
    return phases;
  }

  /// Header files and visibility roles (`Public`, `Private`, `Project`) in
  /// [targetId]'s `PBXHeadersBuildPhase`.
  List<PbxHeaderFile> headersForTarget(
    String targetId, {
    String? sdkRoot,
    String? builtProductsDir,
    p.Context? paths,
  }) {
    final target = targetById(targetId);
    if (target == null) return const [];
    final headers = <PbxHeaderFile>[];
    for (final phaseId in target.stringList('buildPhases')) {
      final phase = object(phaseId);
      if (phase?.isa != 'PBXHeadersBuildPhase') continue;
      for (final buildFileId in phase!.stringList('files')) {
        final buildFile = object(buildFileId);
        if (buildFile == null) continue;
        final fileRefId = buildFile.string('fileRef');
        final resolved = resolveFileReference(
          fileRefId,
          sdkRoot: sdkRoot,
          builtProductsDir: builtProductsDir,
          paths: paths,
        );
        if (resolved == null) continue;
        final attrs = _buildFileAttributes(
          buildFile,
        ).map((attr) => attr.toLowerCase()).toSet();
        final role = attrs.contains('public')
            ? PbxHeaderRole.public
            : attrs.contains('private')
            ? PbxHeaderRole.private
            : PbxHeaderRole.project;
        headers.add(
          PbxHeaderFile(
            buildFileId: buildFile.id,
            fileRefId: fileRefId,
            resolvedPath: resolved,
            role: role,
          ),
        );
      }
    }
    return headers;
  }

  /// `PBXShellScriptBuildPhase` entries declared on [targetId].
  List<PbxShellScriptPhase> shellScriptPhasesForTarget(String targetId) {
    final target = targetById(targetId);
    if (target == null) return const [];
    final phases = <PbxShellScriptPhase>[];
    for (final phaseId in target.stringList('buildPhases')) {
      final phase = object(phaseId);
      if (phase?.isa != 'PBXShellScriptBuildPhase') continue;
      phases.add(
        PbxShellScriptPhase(
          id: phase!.id,
          name: phase.string('name'),
          shellPath: phase.string('shellPath') ?? '/bin/sh',
          shellScript: phase.string('shellScript') ?? '',
          inputPaths: phase.stringList('inputPaths'),
          outputPaths: phase.stringList('outputPaths'),
          inputFileListPaths: phase.stringList('inputFileListPaths'),
          outputFileListPaths: phase.stringList('outputFileListPaths'),
          runOnlyForDeploymentPostprocessing:
              phase.string('runOnlyForDeploymentPostprocessing') == '1',
          alwaysOutOfDate: phase.string('alwaysOutOfDate') == '1',
        ),
      );
    }
    return phases;
  }

  /// Remote SwiftPM package references (`XCRemoteSwiftPackageReference`)
  /// declared in the project.
  List<PbxRemoteSwiftPackage> get remoteSwiftPackages =>
      _projectPackages<PbxRemoteSwiftPackage>(
        'XCRemoteSwiftPackageReference',
        _parseRemoteSwiftPackage,
      );

  /// Local SwiftPM package references (`XCLocalSwiftPackageReference`)
  /// declared in the project.
  List<PbxLocalSwiftPackage> get localSwiftPackages => localSwiftPackagesWith();

  /// Local SwiftPM package references with paths normalized via [paths].
  List<PbxLocalSwiftPackage> localSwiftPackagesWith({p.Context? paths}) {
    final pathContext = paths ?? p.context;
    return _projectPackages<PbxLocalSwiftPackage>(
      'XCLocalSwiftPackageReference',
      (obj) => _parseLocalSwiftPackage(obj, pathContext),
    );
  }

  List<T> _projectPackages<T>(String isa, T? Function(PbxObject obj) parse) {
    final seen = <String>{};
    final result = <T>[];
    void addIfMatching(PbxObject? obj) {
      if (obj?.isa != isa || !seen.add(obj!.id)) return;
      final parsed = parse(obj);
      if (parsed != null) result.add(parsed);
    }

    final root = object(rootObjectId);
    if (root?.isa == 'PBXProject') {
      for (final id in root!.stringList('packageReferences')) {
        addIfMatching(object(id));
      }
    }
    for (final obj in byIsa(isa)) {
      addIfMatching(obj);
    }
    return result;
  }

  /// `XCSwiftPackageProductDependency` entries used by [targetId].
  List<PbxSwiftPackageProductDependency> swiftPackageProductDependencies(
    String targetId, {
    p.Context? paths,
  }) {
    final target = targetById(targetId);
    if (target == null) return const [];
    final pathContext = paths ?? p.context;
    final seen = <String>{};
    final result = <PbxSwiftPackageProductDependency>[];

    void addDependency(String? depId) {
      if (depId == null || !seen.add(depId)) return;
      final dep = object(depId);
      if (dep?.isa != 'XCSwiftPackageProductDependency') return;
      final productName = dep!.string('productName');
      if (productName == null || productName.isEmpty) return;
      final pkgId = dep.string('package');
      final pkgObj = object(pkgId);
      final remote = pkgObj?.isa == 'XCRemoteSwiftPackageReference'
          ? _parseRemoteSwiftPackage(pkgObj!)
          : null;
      final local = pkgObj?.isa == 'XCLocalSwiftPackageReference'
          ? _parseLocalSwiftPackage(pkgObj!, pathContext)
          : null;
      result.add(
        PbxSwiftPackageProductDependency(
          id: dep.id,
          productName: productName,
          packageReferenceId: pkgId,
          remotePackage: remote,
          localPackage: local,
        ),
      );
    }

    for (final id in target.stringList('packageProductDependencies')) {
      addDependency(id);
    }
    for (final depId in target.stringList('dependencies')) {
      final targetDep = object(depId);
      if (targetDep?.isa == 'PBXTargetDependency') {
        addDependency(targetDep!.string('productRef'));
      }
    }
    return result;
  }

  /// Absolute path of the `PBXFileReference`, `PBXGroup`, or `PBXReferenceProxy`
  /// with [id].
  ///
  /// Handles `<absolute>`, `SOURCE_ROOT`, `PROJECT_DIR`, `SRCROOT`, `<group>`,
  /// plus `SDKROOT` (when [sdkRoot] is provided), `BUILT_PRODUCTS_DIR` (when
  /// [builtProductsDir] is provided), and `DEVELOPER_DIR` (when [developerDir]
  /// is provided).
  String? resolveFileReference(
    String? id, {
    String? sdkRoot,
    String? builtProductsDir,
    String? developerDir,
    p.Context? paths,
  }) {
    final reference = object(id);
    if (reference == null) return null;

    final pathContext = paths ?? p.context;
    var anchorTree = reference.string('sourceTree');
    final path = reference.string('path');
    if (path == null) return null;

    final segments = <String>[];
    String? absoluteGroupBase;
    if (anchorTree == '<group>') {
      var childId = id!;
      final childBase = p.posix.basename(path);
      for (var depth = 0; depth < objects.length; depth++) {
        final parent = _parentGroupOf(childId);
        if (parent == null) break;
        final parentIsa = parent.isa;
        if (parentIsa == 'PBXGroup' || parentIsa == 'PBXVariantGroup') {
          final parentTree = parent.string('sourceTree') ?? '<group>';
          final parentPath = parent.string('path');
          if (parentTree == '<absolute>') {
            anchorTree = '<absolute>';
            if (parentPath != null && parentPath.isNotEmpty) {
              absoluteGroupBase = _effectiveParentGroupPath(
                parentIsa!,
                parentPath,
                childBase,
                segments,
              );
            }
            break;
          }
          if (parentPath != null && parentPath.isNotEmpty) {
            final effectivePath = _effectiveParentGroupPath(
              parentIsa!,
              parentPath,
              childBase,
              segments,
            );
            if (effectivePath != null) {
              segments.insertAll(0, _splitPosixSegments(effectivePath));
            }
          }
          if (parentTree != '<group>') {
            anchorTree = parentTree;
            break;
          }
        }
        childId = parent.id;
      }
    }

    if (anchorTree == '<absolute>') {
      if (absoluteGroupBase == null && segments.isEmpty) return path;
      return pathContext.normalize(
        pathContext.joinAll([
          ?absoluteGroupBase,
          ...segments,
          ..._splitPosixSegments(path),
        ]),
      );
    }
    final String? base = switch (anchorTree) {
      '<group>' ||
      'SOURCE_ROOT' ||
      'PROJECT_DIR' ||
      'SRCROOT' => projectDirectory,
      'SDKROOT' => sdkRoot,
      'BUILT_PRODUCTS_DIR' => builtProductsDir,
      'DEVELOPER_DIR' => developerDir,
      _ => null,
    };
    if (base == null) return null;
    return pathContext.normalize(
      pathContext.joinAll([base, ...segments, ..._splitPosixSegments(path)]),
    );
  }

  /// Absolute on-disk paths contributed to [target] by Xcode 16 synchronized
  /// folder groups (`PBXFileSystemSynchronizedRootGroup`).
  ///
  /// Xcode 16 stopped listing every file in `PBXSourcesBuildPhase`: a target
  /// can instead point at a folder whose contents are members implicitly, so
  /// the build phase is empty and only the folder is named. Walking the folder
  /// is therefore the only way to recover the target's files, and skipping it
  /// is what makes such a target look like it has no sources at all.
  ///
  /// Files and directories listed in a `membershipExceptions` set for [target]
  /// are excluded, matching Xcode's own "remove from target" behaviour.
  List<String> synchronizedFiles(
    PbxObject target, {
    required HostFileSystemInterface fileSystem,
    p.Context? paths,
  }) {
    final pathContext = paths ?? p.context;
    final foundPaths = <String>[];
    for (final groupId in target.stringList('fileSystemSynchronizedGroups')) {
      final group = object(groupId);
      if (group == null) continue;
      final root = resolveFileReference(groupId, paths: pathContext);
      if (root == null || !fileSystem.directory(root).existsSync()) continue;

      final excluded = _membershipExceptions(
        group,
        target,
        root: root,
        pathContext: pathContext,
      );
      for (final path in _walkSynchronizedRoot(root, fileSystem, pathContext)) {
        final canonicalPath = pathContext.canonicalize(path);
        if (_isExcludedPath(canonicalPath, excluded, pathContext)) continue;
        foundPaths.add(path);
      }
    }
    foundPaths.sort();
    return foundPaths;
  }

  /// Canonicalized paths under [root] that [group] excludes from [target].
  Set<String> _membershipExceptions(
    PbxObject group,
    PbxObject target, {
    required String root,
    required p.Context pathContext,
  }) {
    final excluded = <String>{};
    for (final exceptionId in group.stringList('exceptions')) {
      final exception = object(exceptionId);
      if (exception == null) continue;
      // An exception set names the one target it applies to; sets belonging to
      // a sibling target must not hide files from this one.
      if (exception.string('target') != target.id) continue;
      for (final entry in exception.stringList('membershipExceptions')) {
        final segments = _splitPosixSegments(entry);
        if (segments.isEmpty) continue;
        excluded.add(
          pathContext.canonicalize(pathContext.joinAll([root, ...segments])),
        );
      }
    }
    return excluded;
  }

  static bool _isExcludedPath(
    String canonicalPath,
    Set<String> excluded,
    p.Context pathContext,
  ) {
    if (excluded.contains(canonicalPath)) return true;
    for (final prefix in excluded) {
      if (pathContext.isWithin(prefix, canonicalPath)) return true;
    }
    return false;
  }

  /// Files under a synchronized root, treating bundle-shaped directories as
  /// single entries so an `.xcassets` is one resource, not its loose contents.
  static List<String> _walkSynchronizedRoot(
    String root,
    HostFileSystemInterface fileSystem,
    p.Context pathContext,
  ) {
    const bundleDirectories = {
      '.xcassets',
      '.storyboardc',
      '.framework',
      '.xcframework',
      '.bundle',
      '.xcdatamodeld',
      '.xcdatamodel',
      '.mlpackage',
      '.docc',
    };

    final found = <String>[];
    final pending = <String>[root];
    // Bounded walk: pbxproj folders are shallow and this never follows links.
    while (pending.isNotEmpty) {
      final logical = pending.removeLast();
      final directory = fileSystem.directory(logical);
      final List<FileSystemEntity> entries;
      try {
        entries = directory.listSync(followLinks: false);
      } on FileSystemException {
        continue;
      }
      for (final entry in entries) {
        final name = pathContext.basename(entry.path);
        // Xcode ignores dotfiles in synchronized folders.
        if (name.startsWith('.')) continue;
        final path = pathContext.join(logical, name);
        if (entry is Directory) {
          if (bundleDirectories.contains(
            pathContext.extension(name).toLowerCase(),
          )) {
            found.add(path);
          } else {
            pending.add(path);
          }
          continue;
        }
        if (entry is File) found.add(path);
      }
    }
    return found;
  }

  PbxObject? _parentGroupOf(String childId) {
    for (final group in objects.values) {
      final isa = group.isa;
      if (isa != 'PBXGroup' && isa != 'PBXVariantGroup') continue;
      if (group.stringList('children').contains(childId)) return group;
    }
    return null;
  }

  PbxContainerItemProxy? _parseContainerProxy(
    String? proxyId, {
    p.Context? paths,
  }) {
    if (proxyId == null) return null;
    final proxy = object(proxyId);
    if (proxy?.isa != 'PBXContainerItemProxy') return null;
    final portalId = proxy!.string('containerPortal');
    final portal = object(portalId);
    final bool isLocal;
    final String? containerProjectPath;
    if (portalId == rootObjectId || portal?.isa == 'PBXProject') {
      isLocal = true;
      containerProjectPath = null;
    } else if (portal?.isa == 'PBXFileReference') {
      isLocal = false;
      containerProjectPath = resolveFileReference(portalId, paths: paths);
    } else {
      isLocal = false;
      containerProjectPath = null;
    }
    return PbxContainerItemProxy(
      id: proxy.id,
      containerPortalId: portalId,
      containerProjectPath: containerProjectPath,
      proxyType: proxy.string('proxyType'),
      remoteGlobalId: proxy.string('remoteGlobalIDString'),
      remoteInfo: proxy.string('remoteInfo'),
      isLocal: isLocal,
    );
  }

  Map<String, String> _productReferenceToTargetId() {
    final mapping = <String, String>{};
    for (final target in allNativeTargets) {
      final ref = target.string('productReference');
      if (ref != null && ref.isNotEmpty) {
        mapping[ref] = target.id;
      }
    }
    return mapping;
  }

  PbxRemoteSwiftPackage? _parseRemoteSwiftPackage(PbxObject obj) {
    final url = obj.string('repositoryURL');
    if (url == null || url.isEmpty) return null;
    final rawReq = obj.map('requirement');
    final req = <String, String>{
      for (final entry in rawReq.entries)
        if (entry.value is String) entry.key: entry.value! as String,
    };
    return PbxRemoteSwiftPackage(
      id: obj.id,
      repositoryUrl: url,
      requirementKind: req['kind'] ?? '',
      requirement: req,
    );
  }

  PbxLocalSwiftPackage? _parseLocalSwiftPackage(
    PbxObject obj,
    p.Context pathContext,
  ) {
    final rel = obj.string('relativePath') ?? obj.string('path');
    if (rel == null || rel.isEmpty) return null;
    return PbxLocalSwiftPackage(
      id: obj.id,
      relativePath: rel,
      resolvedPath: localPackagePath(rel, pathContext),
    );
  }

  static List<String> _buildFileAttributes(PbxObject buildFile) {
    final settings = buildFile.map('settings');
    final attrs = settings['ATTRIBUTES'];
    if (attrs is String) return [attrs];
    if (attrs is List) return attrs.whereType<String>().toList();
    return const [];
  }

  static PbxFrameworkKind _classifyFramework(
    PbxObject reference,
    String rawName,
    String? rawPath,
  ) {
    final fileName = rawPath ?? rawName;
    final ext = p.posix.extension(fileName).toLowerCase();
    final fileType =
        reference.string('lastKnownFileType') ??
        reference.string('explicitFileType');
    if (reference.string('sourceTree') == 'SDKROOT') {
      if (ext == '.framework' || fileType == 'wrapper.framework') {
        return PbxFrameworkKind.systemFramework;
      }
      if (ext == '.tbd' || ext == '.dylib' || ext == '.a') {
        return PbxFrameworkKind.systemLibrary;
      }
    }
    return switch (ext) {
      '.framework' => PbxFrameworkKind.framework,
      '.xcframework' => PbxFrameworkKind.xcframework,
      '.a' => PbxFrameworkKind.staticLibrary,
      '.dylib' || '.tbd' => PbxFrameworkKind.dynamicLibrary,
      _ => switch (fileType) {
        'wrapper.framework' => PbxFrameworkKind.framework,
        'wrapper.xcframework' => PbxFrameworkKind.xcframework,
        'archive.ar' => PbxFrameworkKind.staticLibrary,
        'compiled.mach-o.dylib' => PbxFrameworkKind.dynamicLibrary,
        _ => PbxFrameworkKind.other,
      },
    };
  }

  static String _stripLinkName(String name) {
    final base = p.posix.basename(name);
    final ext = p.posix.extension(base).toLowerCase();
    if (ext == '.framework' || ext == '.xcframework') {
      return p.posix.basenameWithoutExtension(base);
    }
    if (ext == '.a' || ext == '.dylib' || ext == '.tbd') {
      final stem = p.posix.basenameWithoutExtension(base);
      return stem.startsWith('lib') && stem.length > 3
          ? stem.substring(3)
          : stem;
    }
    return base;
  }

  static PbxCopyDestination _classifyCopyDestination(int spec) =>
      switch (spec) {
        0 => PbxCopyDestination.absolutePath,
        1 => PbxCopyDestination.wrapper,
        6 => PbxCopyDestination.executables,
        7 => PbxCopyDestination.resources,
        10 => PbxCopyDestination.frameworks,
        11 => PbxCopyDestination.sharedFrameworks,
        12 => PbxCopyDestination.sharedSupport,
        13 || 20 => PbxCopyDestination.plugIns,
        16 => PbxCopyDestination.productsDirectory,
        // `18` is XPCServices; keep raw `dstSubfolderSpec` accessible until
        // downstream switches handle a dedicated enum value.
        18 => PbxCopyDestination.other,
        _ => PbxCopyDestination.other,
      };

  static String? _effectiveParentGroupPath(
    String parentIsa,
    String parentPath,
    String childBase,
    List<String> childSegments,
  ) {
    if (parentIsa == 'PBXVariantGroup' &&
        childSegments.isEmpty &&
        p.posix.basename(parentPath) == childBase) {
      // Some fixtures set PBXVariantGroup.path to the localized resource name
      // (e.g. `InfoPlist.strings`) while children already carry
      // `en.lproj/InfoPlist.strings`; keep only any enclosing directory prefix.
      final dir = p.posix.dirname(parentPath);
      return dir == '.' ? null : dir;
    }
    return parentPath;
  }

  /// The folder an `XCLocalSwiftPackageReference` names. Its `relativePath`
  /// is relative to the project's folder, or absolute: Xcode accepts both,
  /// and XcodeGen writes an absolute one for a package given by absolute path.
  String localPackagePath(String relativePath, p.Context pathContext) {
    if (relativePath.startsWith('/') || pathContext.isAbsolute(relativePath)) {
      return pathContext.normalize(relativePath);
    }
    return pathContext.normalize(
      pathContext.joinAll([
        projectDirectory,
        ..._splitPosixSegments(relativePath),
      ]),
    );
  }

  static List<String> _splitPosixSegments(String path) =>
      path.split('/').where((segment) => segment.isNotEmpty).toList();

  static final _conditionalKeyPattern = RegExp(
    r'^([^\[\]]+?)(\s*(?:\[[^\]]+\])+)$',
  );
  static final _qualifierPattern = RegExp(r'\[([^\]]+)\]');

  static Map<String, Object?> _evaluateConditionalSettings(
    Map<String, Object?> raw, {
    required String configuration,
    String? sdk,
    String? arch,
  }) {
    final resolved = <String, Object?>{};
    final conditionalWinners =
        <
          String,
          ({
            Object? value,
            ({int conditions, int literalCharacters}) specificity,
          })
        >{};

    for (final entry in raw.entries) {
      final match = _conditionalKeyPattern.firstMatch(entry.key);
      if (match == null) {
        resolved[entry.key] = entry.value;
        continue;
      }
      final baseKey = match.group(1)!.trim();
      final candidate = _matchQualifiers(
        match.group(2)!,
        configuration: configuration,
        sdk: sdk,
        arch: arch,
      );
      if (candidate == null) continue;
      final previous = conditionalWinners[baseKey];
      if (previous != null && _isOutranked(candidate, previous.specificity)) {
        continue;
      }
      conditionalWinners[baseKey] = (
        value: entry.value,
        specificity: candidate,
      );
    }

    for (final entry in conditionalWinners.entries) {
      final baseKey = entry.key;
      final winnerValue = entry.value.value;
      resolved[baseKey] = resolved.containsKey(baseKey)
          ? _substituteInheritedValue(winnerValue, resolved[baseKey])
          : winnerValue;
    }
    return resolved;
  }

  static ({int conditions, int literalCharacters})? _matchQualifiers(
    String rawQualifiers, {
    required String configuration,
    String? sdk,
    String? arch,
  }) {
    var conditions = 0;
    var literalCharacters = 0;
    for (final match in _qualifierPattern.allMatches(rawQualifiers)) {
      final qualifier = match.group(1)!;
      final eq = qualifier.indexOf('=');
      final kind = eq < 0 ? 'config' : qualifier.substring(0, eq).trim();
      final pattern = (eq < 0 ? qualifier : qualifier.substring(eq + 1)).trim();
      final actual = switch (kind.toLowerCase()) {
        'config' => configuration,
        'sdk' => sdk,
        'arch' => arch,
        _ => null,
      };
      if (actual == null || !_globMatches(pattern, actual)) return null;
      conditions++;
      literalCharacters += pattern.replaceAll('*', '').length;
    }
    return (conditions: conditions, literalCharacters: literalCharacters);
  }

  static bool _globMatches(String pattern, String actual) => RegExp(
    '^${RegExp.escape(pattern).replaceAll(r'\*', '.*')}\$',
    caseSensitive: false,
  ).hasMatch(actual);

  static bool _isOutranked(
    ({int conditions, int literalCharacters}) candidate,
    ({int conditions, int literalCharacters}) previous,
  ) =>
      candidate.conditions < previous.conditions ||
      (candidate.conditions == previous.conditions &&
          candidate.literalCharacters < previous.literalCharacters);

  static Object? _substituteInheritedValue(Object? value, Object? inherited) {
    if (value is String) {
      if (!value.contains(r'$(inherited)') &&
          !value.contains(r'${inherited}')) {
        return value;
      }
      final replacement = inherited is String
          ? inherited
          : inherited is List
          ? inherited.whereType<String>().join(' ')
          : '';
      return value
          .replaceAll(r'$(inherited)', replacement)
          .replaceAll(r'${inherited}', replacement)
          .trim();
    }
    if (value is List<Object?>) {
      final containsInherited = value.any(
        (item) =>
            item is String &&
            (item.contains(r'$(inherited)') || item.contains(r'${inherited}')),
      );
      if (!containsInherited) return value;
      final expanded = <Object?>[];
      for (final item in value) {
        if (item == r'$(inherited)' || item == r'${inherited}') {
          if (inherited is List) {
            expanded.addAll(inherited);
          } else if (inherited is String && inherited.isNotEmpty) {
            expanded.add(inherited);
          }
        } else if (item is String &&
            (item.contains(r'$(inherited)') ||
                item.contains(r'${inherited}'))) {
          final replacement = inherited is String
              ? inherited
              : inherited is List
              ? inherited.whereType<String>().join(' ')
              : '';
          expanded.add(
            item
                .replaceAll(r'$(inherited)', replacement)
                .replaceAll(r'${inherited}', replacement)
                .trim(),
          );
        } else {
          expanded.add(item);
        }
      }
      return expanded;
    }
    return value;
  }

  Map<String, String> _expansionVariables(
    PbxObject target, {
    required Map<String, Object?> settings,
    required String configuration,
  }) => {
    for (final entry in settings.entries)
      if (entry.value case final String value) entry.key: value,
    'TARGET_NAME': ?target.string('name'),
    'CONFIGURATION': configuration,
    'PROJECT_DIR': projectDirectory,
    'SOURCE_ROOT': projectDirectory,
    'SRCROOT': projectDirectory,
  };

  static bool _isTruthyBuildSetting(String? value) {
    final normalized = value?.trim().toUpperCase();
    return normalized == 'YES' || normalized == 'TRUE' || normalized == '1';
  }

  static List<String> _splitWhitespace(String value) => value
      .split(RegExp(r'\s+'))
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty)
      .toList();

  static Object _parseInfoPlistKeyValue(String value) {
    final normalized = value.trim().toUpperCase();
    if (normalized == 'YES') return true;
    if (normalized == 'NO') return false;
    return value;
  }
}

/// Extensions of files that belong in a target's compile-sources phase.
const _sourceExtensions = {'.swift', '.m', '.mm', '.c', '.cpp', '.cc', '.cxx'};

/// Build inputs Xcode consumes itself rather than target resources.
const _nonResourceExtensions = {
  '.h',
  '.hh',
  '.hpp',
  '.hxx',
  '.pch',
  '.entitlements',
  '.modulemap',
  '.xcconfig',
  '.md',
  '.swiftinterface',
};
