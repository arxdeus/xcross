// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/apple/build_settings/xcconfig.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project.dart';
import 'package:xcross/src/shared/swift_app/project/swiftpm_manifest_info.dart';
import 'package:xcross/src/shared/swift_app/project/xtool_config.dart';
import 'package:xml/xml.dart';

/// Discovers a regular Swift / Xcode iOS project following `xtool 2.0.0`
/// container precedence:
///
/// 1. Explicit [SwiftBuildOptions.projectPath] CLI override
/// 2. `xtool.yml` `project:` field (resolved relative to [root])
/// 3. Single `*.xcworkspace` in [root] (error if more than one)
/// 4. Single `*.xcodeproj` in [root] (error if more than one)
/// 5. `Package.swift` (or versioned `Package@swift-*.swift`)
@internal
final class SwiftProjectDiscovery {
  SwiftProjectDiscovery(this.fileSystem, this.paths)
    : _xtoolReader = XtoolConfigReader(fileSystem, paths),
      _pbxReader = PbxProjectReader(fileSystem, paths),
      _xcconfigResolver = XcconfigResolver(fileSystem, paths);

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final XtoolConfigReader _xtoolReader;
  final PbxProjectReader _pbxReader;
  final XcconfigResolver _xcconfigResolver;

  static final RegExp _versionedManifestPattern = RegExp(
    r'^Package@swift-(.+)\.swift$',
  );

  /// Discovers and describes the Swift / Xcode project at [root].
  SwiftProject discover(
    String root, {
    SwiftBuildOptions options = const SwiftBuildOptions(),
  }) {
    final rootPath = paths.normalize(root);
    final rootDir = fileSystem.directory(rootPath);
    if (!rootDir.existsSync()) {
      throw XcrossError('Project directory does not exist: $rootPath');
    }

    final xtoolPath = _xtoolReader.configPath(rootPath);
    final xtoolConfig = _xtoolReader.loadIfExists(rootPath);
    final resolvedXtoolPath = xtoolConfig == null ? null : xtoolPath;

    final (:kind, :containerPath) = _resolveContainer(
      rootPath: rootPath,
      rootDir: rootDir,
      options: options,
      xtoolConfig: xtoolConfig,
    );

    final resolvedScheme = _nonEmpty(options.scheme) ?? xtoolConfig?.scheme;
    if (kind == SwiftProjectKind.swiftPackage && resolvedScheme != null) {
      throw XcrossError(
        'Schemes are not supported for SwiftPM projects '
        '(got scheme "$resolvedScheme"). Remove --scheme or "scheme:" in '
        '${XtoolConfig.fileName}, or select an Xcode project with --project.',
      );
    }

    return switch (kind) {
      SwiftProjectKind.swiftPackage => _describeSwiftPackage(
        rootPath: rootPath,
        manifestPath: containerPath,
        xtoolConfigPath: resolvedXtoolPath,
        xtoolConfig: xtoolConfig,
        options: options,
      ),
      SwiftProjectKind.xcodeProject => _describeXcodeProject(
        rootPath: rootPath,
        xcodeprojPath: containerPath,
        xtoolConfigPath: resolvedXtoolPath,
        xtoolConfig: xtoolConfig,
        scheme: resolvedScheme,
        options: options,
      ),
      SwiftProjectKind.xcodeWorkspace => _describeXcodeWorkspace(
        rootPath: rootPath,
        workspacePath: containerPath,
        xtoolConfigPath: resolvedXtoolPath,
        xtoolConfig: xtoolConfig,
        scheme: resolvedScheme,
        options: options,
      ),
    };
  }

  /// Resolves layered project and target `.xcconfig` and `.pbxproj` build
  /// settings for [target] under [configuration] without expanding variables.
  static Map<String, String> resolveLayeredBuildSettings(
    PbxProject pbx, {
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    required XcconfigResolver xcconfigResolver,
    required String xcodeprojPath,
    required PbxObject target,
    required String configuration,
    void Function(String xcconfigPath, FormatException error)? onXcconfigError,
  }) {
    final layers = pbx.configurationLayers(
      target,
      preferredConfiguration: configuration,
    );
    final resolvedConfig =
        layers.last.name ?? layers.first.name ?? configuration;
    final projectDir = pbx.projectDirectory;
    var values = <String, String>{
      'CONFIGURATION': resolvedConfig,
      'SRCROOT': projectDir,
      'PROJECT_DIR': projectDir,
      'SOURCE_ROOT': projectDir,
      'PROJECT_NAME': paths.basenameWithoutExtension(xcodeprojPath),
      'TARGET_NAME': ?target.string('name'),
    };
    for (final layer in layers) {
      final xcconfig = layer.xcconfig;
      if (xcconfig != null && fileSystem.file(xcconfig).existsSync()) {
        try {
          final xcconfigValues = xcconfigResolver.readFilesSync(
            [xcconfig],
            configuration: resolvedConfig,
            defaults: values,
          );
          // XcconfigEvaluation.resolved() only returns keys written inside the
          // .xcconfig, so merge them onto existing values rather than replacing.
          values = {
            ...values,
            for (final entry in xcconfigValues.entries)
              entry.key: entry.value
                  .replaceAll(r'$(inherited)', values[entry.key] ?? '')
                  .trim(),
          };
        } on FormatException catch (error) {
          onXcconfigError?.call(xcconfig, error);
        }
      }
      for (final MapEntry(:key, :value) in layer.settings.entries) {
        final raw = switch (value) {
          final String text => text,
          final List<Object?> list => list.whereType<String>().join(' '),
          _ => null,
        };
        if (raw != null) {
          final inherited = values[key] ?? '';
          values[key] = raw.contains(r'$(inherited)')
              ? raw.replaceAll(r'$(inherited)', inherited).trim()
              : raw;
        }
      }
    }
    return values;
  }

  ({SwiftProjectKind kind, String containerPath}) _resolveContainer({
    required String rootPath,
    required Directory rootDir,
    required SwiftBuildOptions options,
    required XtoolConfig? xtoolConfig,
  }) {
    final cliProject = options.projectPath;
    if (cliProject != null) {
      final trimmed = cliProject.trim();
      if (trimmed.isEmpty) {
        throw XcrossError('--project path must not be empty.');
      }
      return _resolveExplicitContainer(
        trimmed,
        rootPath: rootPath,
        source: '--project',
      );
    }

    final configProject = xtoolConfig?.project;
    if (configProject != null) {
      return _resolveExplicitContainer(
        configProject,
        rootPath: rootPath,
        source: '${XtoolConfig.fileName} "project"',
      );
    }

    final entries = rootDir.listSync(followLinks: false);

    final workspaces = _matchingBundleDirs(entries, '.xcworkspace');
    if (workspaces.length > 1) {
      final names = workspaces.map(paths.basename).join(', ');
      throw XcrossError(
        'Multiple .xcworkspace directories found in $rootPath ($names). '
        'Pass --project or set "project:" in ${XtoolConfig.fileName}.',
      );
    }
    if (workspaces.length == 1) {
      return (
        kind: SwiftProjectKind.xcodeWorkspace,
        containerPath: workspaces.single,
      );
    }

    final xcodeProjects = _matchingBundleDirs(entries, '.xcodeproj');
    if (xcodeProjects.length > 1) {
      final names = xcodeProjects.map(paths.basename).join(', ');
      throw XcrossError(
        'Multiple .xcodeproj directories found in $rootPath ($names). '
        'Pass --project or set "project:" in ${XtoolConfig.fileName}.',
      );
    }
    if (xcodeProjects.length == 1) {
      return (
        kind: SwiftProjectKind.xcodeProject,
        containerPath: xcodeProjects.single,
      );
    }

    final manifest = _findSwiftManifestInDirectory(rootPath, entries: entries);
    if (manifest != null) {
      return (kind: SwiftProjectKind.swiftPackage, containerPath: manifest);
    }

    throw XcrossError(
      'No Swift project found in $rootPath. Expected a .xcworkspace, '
      '.xcodeproj, or Package.swift.',
    );
  }

  ({SwiftProjectKind kind, String containerPath}) _resolveExplicitContainer(
    String rawPath, {
    required String rootPath,
    required String source,
  }) {
    final resolved = paths.isAbsolute(rawPath)
        ? paths.normalize(rawPath)
        : paths.normalize(paths.join(rootPath, rawPath));
    final name = paths.basename(resolved);

    if (name.endsWith('.xcworkspace')) {
      if (!fileSystem.directory(resolved).existsSync()) {
        throw XcrossError('$source: Xcode workspace not found at $resolved.');
      }
      return (kind: SwiftProjectKind.xcodeWorkspace, containerPath: resolved);
    }

    if (name.endsWith('.xcodeproj')) {
      if (!fileSystem.directory(resolved).existsSync()) {
        throw XcrossError('$source: Xcode project not found at $resolved.');
      }
      return (kind: SwiftProjectKind.xcodeProject, containerPath: resolved);
    }

    if (_isSwiftManifestName(name)) {
      if (!fileSystem.file(resolved).existsSync()) {
        throw XcrossError('$source: SwiftPM manifest not found at $resolved.');
      }
      return (kind: SwiftProjectKind.swiftPackage, containerPath: resolved);
    }

    final dir = fileSystem.directory(resolved);
    if (dir.existsSync()) {
      final manifest = _findSwiftManifestInDirectory(resolved);
      if (manifest != null) {
        return (kind: SwiftProjectKind.swiftPackage, containerPath: manifest);
      }
      throw XcrossError(
        '$source: directory $resolved is not a .xcworkspace or .xcodeproj '
        'and contains no Package.swift.',
      );
    }

    if (fileSystem.file(resolved).existsSync()) {
      throw XcrossError(
        '$source: unsupported project file "$resolved" (expected '
        'Package.swift, .xcodeproj, or .xcworkspace).',
      );
    }

    throw XcrossError('$source: project path does not exist: $resolved.');
  }

  List<String> _matchingBundleDirs(
    List<FileSystemEntity> entries,
    String suffix,
  ) {
    final result = <String>[];
    for (final entity in entries) {
      if (entity is! Directory) continue;
      final name = paths.basename(entity.path);
      if (name.startsWith('.') || !name.endsWith(suffix)) continue;
      result.add(paths.normalize(entity.path));
    }
    result.sort();
    return result;
  }

  String? _findSwiftManifestInDirectory(
    String directoryPath, {
    List<FileSystemEntity>? entries,
  }) {
    final standard = paths.join(directoryPath, 'Package.swift');
    if (fileSystem.file(standard).existsSync()) return standard;

    final list =
        entries ??
        fileSystem.directory(directoryPath).listSync(followLinks: false);
    final versioned = <({String path, List<int> version})>[];
    for (final entity in list) {
      if (entity is! File) continue;
      final name = paths.basename(entity.path);
      final match = _versionedManifestPattern.firstMatch(name);
      if (match == null) continue;
      versioned.add((
        path: paths.normalize(entity.path),
        version: _parseVersionParts(match.group(1)!),
      ));
    }
    if (versioned.isEmpty) return null;
    versioned.sort((left, right) {
      final byVersion = _compareVersionsDesc(left.version, right.version);
      return byVersion != 0 ? byVersion : left.path.compareTo(right.path);
    });
    return versioned.first.path;
  }

  SwiftProject _describeSwiftPackage({
    required String rootPath,
    required String manifestPath,
    required String? xtoolConfigPath,
    required XtoolConfig? xtoolConfig,
    required SwiftBuildOptions options,
  }) {
    final manifestText = fileSystem.file(manifestPath).readAsStringSync();
    final manifest = SwiftPmManifestInfo.tryParseManifestFallback(manifestText);
    final extensionProducts = {
      for (final ext
          in xtoolConfig?.extensions ?? const <XtoolExtensionConfig>[])
        ext.product,
    };
    final candidateProducts = <String>[
      for (final product in manifest?.products ?? const <SwiftPmProductInfo>[])
        if (!extensionProducts.contains(product.name)) product.name,
    ];
    final inferredProduct = candidateProducts.length == 1
        ? candidateProducts.single
        : (candidateProducts.isEmpty && manifest?.executableTargets.length == 1
              ? manifest!.executableTargets.single.name
              : null);

    final product =
        _nonEmpty(options.product) ?? xtoolConfig?.product ?? inferredProduct;
    final bundleId =
        _nonEmpty(options.bundleId) ??
        (product != null
            ? xtoolConfig?.tryResolveBundleId(product)
            : xtoolConfig?.bundleID);
    final appName =
        _nonEmpty(options.appName) ??
        product ??
        manifest?.name ??
        paths.basename(rootPath);

    return SwiftProject(
      root: rootPath,
      kind: SwiftProjectKind.swiftPackage,
      containerPath: manifestPath,
      xtoolConfigPath: xtoolConfigPath,
      xtoolConfig: xtoolConfig,
      product: product,
      bundleId: bundleId,
      appName: appName,
      iosDeploymentTarget: manifest?.iosDeploymentTarget,
      manifestInfo: manifest,
    );
  }

  SwiftProject _describeXcodeProject({
    required String rootPath,
    required String xcodeprojPath,
    required String? xtoolConfigPath,
    required XtoolConfig? xtoolConfig,
    required String? scheme,
    required SwiftBuildOptions options,
  }) {
    final metadata = _readXcodeprojMetadata(
      xcodeprojPath,
      configuration: options.configuration.xcodeName,
      preferredTargetName: _nonEmpty(options.product) ?? scheme,
    );
    final containerName = paths.basenameWithoutExtension(xcodeprojPath);
    final product =
        _nonEmpty(options.product) ??
        xtoolConfig?.product ??
        metadata.productName ??
        scheme ??
        containerName;
    final bundleId =
        _nonEmpty(options.bundleId) ??
        xtoolConfig?.tryResolveBundleId(product) ??
        metadata.bundleId;
    final appName =
        _nonEmpty(options.appName) ?? metadata.productName ?? product;

    return SwiftProject(
      root: rootPath,
      kind: SwiftProjectKind.xcodeProject,
      containerPath: xcodeprojPath,
      xtoolConfigPath: xtoolConfigPath,
      xtoolConfig: xtoolConfig,
      scheme: scheme,
      product: product,
      bundleId: bundleId,
      appName: appName,
      iosDeploymentTarget: metadata.iosDeploymentTarget,
    );
  }

  SwiftProject _describeXcodeWorkspace({
    required String rootPath,
    required String workspacePath,
    required String? xtoolConfigPath,
    required XtoolConfig? xtoolConfig,
    required String? scheme,
    required SwiftBuildOptions options,
  }) {
    final referencedProjects = _workspaceProjectPaths(workspacePath);
    final chosenProject = _pickWorkspaceProject(
      referencedProjects,
      preferredName: _nonEmpty(options.product) ?? scheme,
    );
    final metadata = chosenProject == null
        ? (productName: null, bundleId: null, iosDeploymentTarget: null)
        : _readXcodeprojMetadata(
            chosenProject,
            configuration: options.configuration.xcodeName,
            preferredTargetName: _nonEmpty(options.product) ?? scheme,
          );
    final containerName = paths.basenameWithoutExtension(workspacePath);
    final product =
        _nonEmpty(options.product) ??
        xtoolConfig?.product ??
        metadata.productName ??
        scheme ??
        containerName;
    final bundleId =
        _nonEmpty(options.bundleId) ??
        xtoolConfig?.tryResolveBundleId(product) ??
        metadata.bundleId;
    final appName =
        _nonEmpty(options.appName) ?? metadata.productName ?? product;

    return SwiftProject(
      root: rootPath,
      kind: SwiftProjectKind.xcodeWorkspace,
      containerPath: workspacePath,
      xtoolConfigPath: xtoolConfigPath,
      xtoolConfig: xtoolConfig,
      scheme: scheme,
      product: product,
      bundleId: bundleId,
      appName: appName,
      iosDeploymentTarget: metadata.iosDeploymentTarget,
    );
  }

  ({String? productName, String? bundleId, String? iosDeploymentTarget})
  _readXcodeprojMetadata(
    String xcodeprojPath, {
    required String configuration,
    String? preferredTargetName,
  }) {
    final pbxprojPath = paths.join(xcodeprojPath, 'project.pbxproj');
    final pbx = _pbxReader.parseFile(pbxprojPath);
    if (pbx == null) {
      return (productName: null, bundleId: null, iosDeploymentTarget: null);
    }

    final target = _selectXcodeTarget(pbx, preferredName: preferredTargetName);
    if (target == null) {
      return (productName: null, bundleId: null, iosDeploymentTarget: null);
    }

    final values = resolveLayeredBuildSettings(
      pbx,
      fileSystem: fileSystem,
      paths: paths,
      xcconfigResolver: _xcconfigResolver,
      xcodeprojPath: xcodeprojPath,
      target: target,
      configuration: configuration,
    );

    String? expandedSetting(String key) {
      final raw = values[key];
      if (raw == null) return null;
      try {
        final expanded = expandBuildSettings(
          raw,
          values,
          preserveUnknown: true,
        ).trim();
        if (expanded.isEmpty || expanded.contains(r'$')) return null;
        return expanded;
      } on FormatException {
        return null;
      }
    }

    return (
      productName:
          expandedSetting('PRODUCT_NAME') ??
          _nonEmpty(target.string('productName')) ??
          _nonEmpty(target.string('name')),
      bundleId: expandedSetting('PRODUCT_BUNDLE_IDENTIFIER'),
      iosDeploymentTarget: expandedSetting('IPHONEOS_DEPLOYMENT_TARGET'),
    );
  }

  PbxObject? _selectXcodeTarget(PbxProject pbx, {String? preferredName}) {
    if (preferredName != null) {
      for (final target in pbx.nativeTargets) {
        if (target.string('productType') ==
                'com.apple.product-type.application' &&
            target.string('name') == preferredName) {
          return target;
        }
      }
      for (final target in pbx.nativeTargets) {
        if (target.string('name') == preferredName) return target;
      }
    }
    return pbx.applicationTarget;
  }

  List<String> _workspaceProjectPaths(String workspacePath) {
    final dataFile = fileSystem.file(
      paths.join(workspacePath, 'contents.xcworkspacedata'),
    );
    if (!dataFile.existsSync()) return const [];
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(dataFile.readAsStringSync());
    } on XmlException {
      return const [];
    }

    final workspaceParent = paths.dirname(workspacePath);
    final result = <String>[];
    void visit(XmlElement element, String currentDir) {
      if (element.name.local == 'Group') {
        final nextDir = _resolveWorkspaceLocation(
          element.getAttribute('location'),
          currentDir: currentDir,
          containerDir: workspaceParent,
        );
        for (final child in element.childElements) {
          visit(child, nextDir ?? currentDir);
        }
        return;
      }
      if (element.name.local == 'FileRef') {
        final resolved = _resolveWorkspaceLocation(
          element.getAttribute('location'),
          currentDir: currentDir,
          containerDir: workspaceParent,
        );
        if (resolved != null &&
            resolved.endsWith('.xcodeproj') &&
            fileSystem.directory(resolved).existsSync()) {
          result.add(resolved);
        }
        return;
      }
      for (final child in element.childElements) {
        visit(child, currentDir);
      }
    }

    visit(doc.rootElement, workspaceParent);
    return result;
  }

  String? _resolveWorkspaceLocation(
    String? location, {
    required String currentDir,
    required String containerDir,
  }) {
    if (location == null || location.isEmpty) return null;
    final colon = location.indexOf(':');
    if (colon < 0) return null;
    final kind = location.substring(0, colon);
    final rel = location.substring(colon + 1);
    if (rel.isEmpty) return null;
    return switch (kind) {
      'group' => paths.normalize(paths.join(currentDir, rel)),
      'container' => paths.normalize(paths.join(containerDir, rel)),
      'absolute' => paths.normalize(rel),
      _ => null,
    };
  }

  String? _pickWorkspaceProject(
    List<String> projects, {
    String? preferredName,
  }) {
    if (projects.isEmpty) return null;
    if (preferredName != null) {
      for (final project in projects) {
        if (paths.basenameWithoutExtension(project) == preferredName) {
          return project;
        }
      }
    }
    if (projects.length == 1) return projects.single;
    for (final project in projects) {
      final pbx = _pbxReader.parseFile(paths.join(project, 'project.pbxproj'));
      if (pbx?.applicationTarget != null) return project;
    }
    return projects.first;
  }

  static bool _isSwiftManifestName(String name) =>
      name == 'Package.swift' || _versionedManifestPattern.hasMatch(name);

  static List<int> _parseVersionParts(String version) {
    final parts = <int>[];
    for (final segment in version.split('.')) {
      final parsed = int.tryParse(segment);
      if (parsed == null) break;
      parts.add(parsed);
    }
    return parts;
  }

  static int _compareVersionsDesc(List<int> left, List<int> right) {
    final maxLen = left.length > right.length ? left.length : right.length;
    for (var i = 0; i < maxLen; i++) {
      final a = i < left.length ? left[i] : 0;
      final b = i < right.length ? right[i] : 0;
      if (a != b) return b.compareTo(a);
    }
    return 0;
  }

  static String? _nonEmpty(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }
}
