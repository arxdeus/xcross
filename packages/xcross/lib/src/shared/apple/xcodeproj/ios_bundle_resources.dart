// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:collection';
import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/swiftpm/recursive_directory_copy.dart';

/// What [IosBundleResources.stage] could not copy as-is and left for the
/// resource compiler: Xcode compiles these rather than copying them.
@internal
@immutable
final class StagedIosResources {
  const StagedIosResources({
    this.assetCatalogs = const [],
    this.storyboards = const [],
    this.xcstringsFiles = const [],
    this.xibFiles = const [],
    this.appIconName,
    this.alternateAppIconNames = const [],
    this.includeAllAppIcons = false,
    this.accentColorName,
    this.deviceFamily,
    this.infoPlistPath,
  });

  /// Absolute paths of the target's `.xcassets`, in build phase order.
  final List<String> assetCatalogs;

  /// Absolute paths of `.storyboard` sources with no precompiled
  /// `.storyboardc` beside them.
  final List<String> storyboards;

  /// Absolute paths of `.xcstrings` String Catalog sources to compile into
  /// localized `.strings`/`.stringsdict` tables.
  final List<String> xcstringsFiles;

  /// Absolute paths of `.xib` sources with no precompiled `.nib` beside them.
  final List<String> xibFiles;

  /// The target's `ASSETCATALOG_COMPILER_APPICON_NAME`, before build-setting
  /// substitution.
  final String? appIconName;

  /// `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`, space separated.
  final List<String> alternateAppIconNames;

  /// `ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS = YES`: every other
  /// app icon set is an alternate icon.
  final bool includeAllAppIcons;

  /// `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME`, when set literally.
  final String? accentColorName;

  /// `TARGETED_DEVICE_FAMILY` (`"1,2"` -> `[1, 2]`), what Xcode writes as
  /// `UIDeviceFamily` and passes to `actool` as target devices. Null when
  /// unset or unreadable.
  final List<int>? deviceFamily;

  /// Resolved INFOPLIST_FILE of the selected application target.
  final String? infoPlistPath;

  /// The uncompiled storyboard named [name] (`LaunchScreen`), or null.
  String? storyboard(String name, p.Context paths) => storyboards
      .where((path) => paths.basenameWithoutExtension(path) == name)
      .firstOrNull;
}

/// Stages the application target's Xcode resources into an app bundle.
@internal
final class IosBundleResources {
  IosBundleResources(
    this.fileSystem,
    this.paths,
    this.projects, {
    required this.copier,
  });
  final RecursiveDirectoryCopier copier;

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final PbxProjectReader projects;

  Future<StagedIosResources> storyboardInputs({
    required String projectRoot,
    required String configuration,
  }) => _collect(projectRoot: projectRoot, configuration: configuration);

  /// Copies the target's resources into [bundleDir] and returns the asset
  /// catalogs and storyboards that need compiling instead.
  Future<StagedIosResources> stage({
    required String projectRoot,
    required String bundleDir,
    String configuration = 'Debug',
    String? iosDirectory,
    bool skipDevelopmentAssets = false,
    void Function(String message)? warn,
  }) => _collect(
    projectRoot: projectRoot,
    bundleDir: bundleDir,
    configuration: configuration,
    iosDirectory: iosDirectory,
    skipDevelopmentAssets: skipDevelopmentAssets,
    warn: warn,
  );

  Future<StagedIosResources> _collect({
    required String projectRoot,
    required String configuration,
    String? bundleDir,
    String? iosDirectory,
    bool skipDevelopmentAssets = false,
    void Function(String message)? warn,
  }) async {
    final iosDir = iosDirectory ?? paths.join(projectRoot, 'ios');
    final pbxprojPath = projects.findPbxprojIn(iosDir);
    final project = pbxprojPath == null
        ? null
        : projects.parseFile(pbxprojPath);
    final target = project?.applicationTarget;
    if (project == null || target == null) {
      return iosDirectory == null
          ? _conventionalResources(projectRoot)
          : const StagedIosResources();
    }
    final catalogs = <String>[];
    final storyboards = <String>[];
    final xcstringsFiles = <String>[];
    final xibFiles = <String>[];
    final missing = <String>[];
    final skipHidden = iosDirectory != null;
    String? relocated(String source) =>
        _findRelocatedResource(iosDir, source, skipHidden: skipHidden);

    final infoPlist = _resolveBuildSettingPath(
      project,
      project.buildSetting(
        target,
        'INFOPLIST_FILE',
        configuration: configuration,
      ),
    );
    final resources = <String>{
      ...project.buildPhaseFiles(target, 'PBXResourcesBuildPhase'),
      ...project
          .synchronizedFiles(target, fileSystem: fileSystem)
          .where(PbxProject.isTargetResource),
    };
    final developmentAssets = skipDevelopmentAssets
        ? _developmentAssetPaths(project, target, configuration)
        : const <String>[];
    for (var source in resources) {
      if (bundleDir == null && paths.extension(source) != '.storyboard') {
        continue;
      }
      if (developmentAssets.any(
        (dir) => paths.equals(dir, source) || paths.isWithin(dir, source),
      )) {
        continue;
      }
      if (paths.extension(source) == '.xcassets') {
        final catalog = _sourceType(source) != FileSystemEntityType.notFound
            ? source
            : relocated(source);
        if (catalog != null) catalogs.add(catalog);
        continue;
      }
      if (infoPlist != null && paths.equals(source, infoPlist)) continue;

      if (paths.extension(source) == '.storyboard') {
        final compiled = paths.setExtension(source, '.storyboardc');
        if (_sourceType(compiled) == FileSystemEntityType.notFound &&
            relocated(compiled) == null) {
          final storyboard =
              _sourceType(source) != FileSystemEntityType.notFound
              ? source
              : relocated(source);
          if (storyboard != null) storyboards.add(storyboard);
          continue;
        }
        source = compiled;
      }

      if (bundleDir == null) continue;
      if (paths.extension(source).toLowerCase() == '.xcstrings') {
        final xcstrings = _sourceType(source) != FileSystemEntityType.notFound
            ? source
            : relocated(source);
        if (xcstrings != null) {
          xcstringsFiles.add(xcstrings);
        } else {
          missing.add(paths.relative(source, from: iosDir));
        }
        continue;
      }

      if (paths.extension(source).toLowerCase() == '.xib') {
        final compiled = paths.setExtension(source, '.nib');
        if (_sourceType(compiled) == FileSystemEntityType.notFound &&
            relocated(compiled) == null) {
          final xib = _sourceType(source) != FileSystemEntityType.notFound
              ? source
              : relocated(source);
          if (xib != null) {
            xibFiles.add(xib);
          } else {
            missing.add(paths.relative(source, from: iosDir));
          }
          continue;
        }
        source = compiled;
      }

      var sourceType = _sourceType(source);
      if (sourceType == FileSystemEntityType.notFound) {
        final found = relocated(source);
        if (found == null) {
          missing.add(paths.relative(source, from: iosDir));
          continue;
        }
        source = found;
        sourceType = _sourceType(source);
      }

      final localization = _nearestLocalization(source);
      final isBaseStoryboard =
          paths.extension(source) == '.storyboardc' &&
          localization != null &&
          paths.basename(localization) == 'Base.lproj';
      final destinationDirectory = localization == null || isBaseStoryboard
          ? bundleDir
          : paths.join(bundleDir, paths.basename(localization));
      final destination = paths.join(
        destinationDirectory,
        paths.basename(source),
      );
      await fileSystem.directory(destinationDirectory).create(recursive: true);

      if (sourceType == FileSystemEntityType.directory) {
        final existing = fileSystem.directory(destination);
        if (existing.existsSync()) await existing.delete(recursive: true);
        await copier.copy(source, destination);
      } else if (sourceType == FileSystemEntityType.file &&
          paths.basename(source) == 'AppFrameworkInfo.plist') {
        // Flutter's template lists it in Runner's Resources phase, and
        // Xcode's CopyPlistFile ships it as a binary plist (byte-identical
        // to this conversion, measured with Xcode 26.6).
        await fileSystem
            .file(destination)
            .writeAsBytes(
              binaryPlistResource(await fileSystem.file(source).readAsString()),
            );
      } else if (sourceType == FileSystemEntityType.file) {
        await fileSystem.file(source).copy(fileSystem.file(destination).path);
      }
    }
    if (missing.isNotEmpty) {
      warn?.call('Skipping missing bundle resources: ${missing.join(', ')}');
    }
    final settings = project.buildSettings(
      target,
      preferredConfiguration: configuration,
    );
    String? setting(String key) {
      final value = settings[key];
      final text = switch (value) {
        final String s => s.trim(),
        final num n => '$n',
        _ => null,
      };
      return text == null || text.isEmpty ? null : text;
    }

    String? literal(String key) {
      final text = setting(key);
      return text == null || text.contains(r'$') ? null : text;
    }

    final family = literal(
      'TARGETED_DEVICE_FAMILY',
    )?.split(',').map((v) => int.tryParse(v.trim())).nonNulls.toList();
    return StagedIosResources(
      assetCatalogs: catalogs,
      storyboards: storyboards,
      xcstringsFiles: xcstringsFiles,
      xibFiles: xibFiles,
      appIconName: setting('ASSETCATALOG_COMPILER_APPICON_NAME'),
      alternateAppIconNames:
          literal(
            'ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES',
          )?.split(RegExp(r'\s+')).where((n) => n.isNotEmpty).toList() ??
          const [],
      includeAllAppIcons:
          literal('ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS') == 'YES',
      accentColorName: literal(
        'ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME',
      ),
      infoPlistPath: infoPlist,
      deviceFamily: family == null || family.isEmpty ? null : family,
    );
  }

  /// The Flutter template's layout, for a project whose Xcode project cannot
  /// be read: `ios/Runner/Assets.xcassets` and `ios/Runner/Base.lproj`.
  StagedIosResources _conventionalResources(String projectRoot) {
    final runner = paths.join(projectRoot, 'ios', 'Runner');
    final catalog = paths.join(runner, 'Assets.xcassets');
    final base = paths.join(runner, 'Base.lproj');
    return StagedIosResources(
      assetCatalogs: [if (fileSystem.directory(catalog).existsSync()) catalog],
      storyboards: [
        for (final name in ['LaunchScreen', 'Main'])
          if (fileSystem
                  .file(paths.join(base, '$name.storyboard'))
                  .existsSync() &&
              !fileSystem
                  .directory(paths.join(base, '$name.storyboardc'))
                  .existsSync())
            paths.join(base, '$name.storyboard'),
      ],
    );
  }

  List<String> _developmentAssetPaths(
    PbxProject project,
    PbxObject target,
    String configuration,
  ) {
    final value = project.buildSettings(
      target,
      preferredConfiguration: configuration,
    )['DEVELOPMENT_ASSET_PATHS'];
    final entries = switch (value) {
      final String s => RegExp(
        r'"([^"]*)"|(\S+)',
      ).allMatches(s).map((m) => m.group(1) ?? m.group(2)!).toList(),
      final List<Object?> list => list.whereType<String>().toList(),
      _ => const <String>[],
    };
    return [
      for (final entry in entries) ?_resolveBuildSettingPath(project, entry),
    ];
  }

  FileSystemEntityType _sourceType(String source) {
    if (fileSystem.link(source).existsSync()) return FileSystemEntityType.link;
    if (fileSystem.directory(source).existsSync()) {
      return FileSystemEntityType.directory;
    }
    if (fileSystem.file(source).existsSync()) return FileSystemEntityType.file;
    return FileSystemEntityType.notFound;
  }

  String? _findRelocatedResource(
    String iosDir,
    String unresolved, {
    bool skipHidden = false,
  }) {
    final ios = fileSystem.directory(iosDir);
    if (!ios.existsSync()) return null;
    final name = paths.basename(unresolved);
    final entries = skipHidden
        ? _visibleEntries(ios)
        : ios.listSync(recursive: true, followLinks: false);
    final matches = entries
        .where((entity) => paths.basename(entity.path) == name)
        .map(
          (entity) =>
              paths.join(iosDir, paths.relative(entity.path, from: ios.path)),
        )
        .toList();
    return matches.length == 1 ? matches.single : null;
  }

  List<FileSystemEntity> _visibleEntries(Directory directory) => [
    for (final entity in directory.listSync(followLinks: false))
      if (!paths.basename(entity.path).startsWith('.')) ...[
        entity,
        if (entity is Directory) ..._visibleEntries(entity),
      ],
  ];

  String? _resolveBuildSettingPath(PbxProject project, String? value) {
    if (value == null || value.isEmpty || value.contains(r'$')) return null;
    return paths.normalize(
      paths.isAbsolute(value)
          ? value
          : paths.join(project.projectDirectory, value),
    );
  }

  String? _nearestLocalization(String path) {
    var directory = paths.dirname(path);
    while (directory != paths.dirname(directory)) {
      if (paths.extension(directory) == '.lproj') return directory;
      directory = paths.dirname(directory);
    }
    return null;
  }
}

/// [xml] (a property list) re-encoded as `bplist00`, as Xcode's
/// `CopyPlistFile` writes a `.plist` resource (`builtin-copyPlist
/// --convert binary1`).
@internal
List<int> binaryPlistResource(String xml) {
  final value = PropertyListSerialization.propertyListWithString(xml);
  final data = PropertyListSerialization.dataWithPropertyList(
    value is Map<Object?, Object?>
        ? SplayTreeMap<String, Object?>.from(value)
        : value,
  );
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}
