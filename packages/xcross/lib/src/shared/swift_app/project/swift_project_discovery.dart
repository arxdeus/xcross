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
import 'package:xcross/src/shared/apple/xcodeproj/xcscheme_reader.dart';
import 'package:xcross/src/shared/apple/xcodeproj/xcworkspace_reader.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_config.dart';
import 'package:xcross/src/shared/swift_app/project/swiftpm_manifest_info.dart';

/// Discovers a regular Swift / Xcode iOS project using standard container
/// precedence:
///
/// 1. Explicit [SwiftBuildOptions.projectPath] CLI override
/// 2. `xcross_project.yaml` `swift.project` field (resolved relative to [root])
/// 3. Single `*.xcworkspace` in [root] (error if more than one)
/// 4. Single `*.xcodeproj` in [root] (error if more than one)
/// 5. `Package.swift` (or versioned `Package@swift-*.swift`)
@internal
final class SwiftProjectDiscovery {
  SwiftProjectDiscovery(this.fileSystem, this.paths)
    : _configReader = SwiftProjectConfigReader(fileSystem, paths),
      _pbxReader = PbxProjectReader(fileSystem, paths),
      _xcconfigResolver = XcconfigResolver(fileSystem, paths);

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final SwiftProjectConfigReader _configReader;
  final PbxProjectReader _pbxReader;
  final XcconfigResolver _xcconfigResolver;

  static final RegExp _versionedManifestPattern = RegExp(
    r'^Package@swift-(.+)\.swift$',
  );
  static final RegExp _conditionalKeyPattern = RegExp(
    r'^([^\[\]]+?)(\s*(?:\[[^\]]+\])+)$',
  );
  static final RegExp _qualifierPattern = RegExp(r'\[([^\]]+)\]');
  static final RegExp _inheritedPattern = RegExp(
    r'\$\((?:inherited)\)|\$\{(?:inherited)\}',
  );

  /// Discovers and describes the Swift / Xcode project at [root].
  SwiftProject discover(
    String root, {
    SwiftBuildOptions options = const SwiftBuildOptions(),
  }) {
    final rootPath = paths.normalize(paths.absolute(root));
    final rootDir = fileSystem.directory(rootPath);
    if (!rootDir.existsSync()) {
      throw XcrossError('Project directory does not exist: $rootPath');
    }

    final configPath = _configReader.configPath(rootPath);
    final projectConfig = _configReader.loadIfExists(rootPath);
    final resolvedConfigPath = projectConfig == null ? null : configPath;

    final (:kind, :containerPath) = _resolveContainer(
      rootPath: rootPath,
      rootDir: rootDir,
      options: options,
      projectConfig: projectConfig,
    );

    final resolvedScheme = _nonEmpty(options.scheme) ?? projectConfig?.scheme;
    if (kind == SwiftProjectKind.swiftPackage && resolvedScheme != null) {
      throw XcrossError(
        'Schemes are not supported for SwiftPM projects '
        '(got scheme "$resolvedScheme"). Remove --scheme or "swift.scheme" in '
        '${SwiftProjectConfig.fileName}, or select an Xcode project with --project.',
      );
    }

    return switch (kind) {
      SwiftProjectKind.swiftPackage => _describeSwiftPackage(
        rootPath: rootPath,
        manifestPath: containerPath,
        projectConfigPath: resolvedConfigPath,
        projectConfig: projectConfig,
        options: options,
      ),
      SwiftProjectKind.xcodeProject => _describeXcodeProject(
        rootPath: rootPath,
        xcodeprojPath: containerPath,
        projectConfigPath: resolvedConfigPath,
        projectConfig: projectConfig,
        scheme: resolvedScheme,
        options: options,
      ),
      SwiftProjectKind.xcodeWorkspace => _describeXcodeWorkspace(
        rootPath: rootPath,
        workspacePath: containerPath,
        projectConfigPath: resolvedConfigPath,
        projectConfig: projectConfig,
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
    String sdk = 'iphoneos',
    String arch = 'arm64',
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
            sdk: sdk,
            arch: arch,
            defaults: values,
          );
          // XcconfigEvaluation.resolved() only returns keys written inside the
          // .xcconfig, so merge them onto existing values rather than replacing.
          values = {
            ...values,
            for (final entry in xcconfigValues.entries)
              entry.key: entry.value
                  .replaceAll(_inheritedPattern, values[entry.key] ?? '')
                  .trim(),
          };
        } on FormatException catch (error) {
          onXcconfigError?.call(xcconfig, error);
        }
      }
      final unconditional = <MapEntry<String, Object?>>[];
      final conditional =
          <
            ({
              String baseKey,
              int conditions,
              int literalCharacters,
              int index,
              Object? value,
            })
          >[];
      var index = 0;
      for (final entry in layer.settings.entries) {
        final match = _conditionalKeyPattern.firstMatch(entry.key);
        if (match == null) {
          unconditional.add(entry);
        } else {
          final specificity = _matchQualifiers(
            match.group(2)!,
            configuration: resolvedConfig,
            sdk: sdk,
            arch: arch,
          );
          if (specificity != null) {
            conditional.add((
              baseKey: match.group(1)!.trim(),
              conditions: specificity.conditions,
              literalCharacters: specificity.literalCharacters,
              index: index,
              value: entry.value,
            ));
          }
        }
        index++;
      }

      for (final entry in unconditional) {
        _applyRawBuildSetting(values, entry.key, entry.value);
      }

      conditional.sort((a, b) {
        final byConditions = a.conditions.compareTo(b.conditions);
        if (byConditions != 0) return byConditions;
        final byLiterals = a.literalCharacters.compareTo(b.literalCharacters);
        if (byLiterals != 0) return byLiterals;
        return a.index.compareTo(b.index);
      });
      for (final entry in conditional) {
        _applyRawBuildSetting(values, entry.baseKey, entry.value);
      }
    }
    return values;
  }

  static void _applyRawBuildSetting(
    Map<String, String> values,
    String key,
    Object? value,
  ) {
    final raw = switch (value) {
      final String text => text,
      final List<Object?> list => list.whereType<String>().join(' '),
      _ => null,
    };
    if (raw == null) return;
    final inherited = values[key] ?? '';
    values[key] = _inheritedPattern.hasMatch(raw)
        ? raw.replaceAll(_inheritedPattern, inherited).trim()
        : raw;
  }

  static ({int conditions, int literalCharacters})? _matchQualifiers(
    String rawQualifiers, {
    required String configuration,
    required String sdk,
    required String arch,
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

  ({SwiftProjectKind kind, String containerPath}) _resolveContainer({
    required String rootPath,
    required Directory rootDir,
    required SwiftBuildOptions options,
    required SwiftProjectConfig? projectConfig,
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

    final configProject = projectConfig?.project;
    if (configProject != null) {
      return _resolveExplicitContainer(
        configProject,
        rootPath: rootPath,
        source: '${SwiftProjectConfig.fileName} "swift.project"',
      );
    }

    final entries = rootDir.listSync(followLinks: false);

    final workspaces = _matchingBundleDirs(rootPath, entries, '.xcworkspace');
    if (workspaces.length > 1) {
      final names = workspaces.map(paths.basename).join(', ');
      throw XcrossError(
        'Multiple .xcworkspace directories found in $rootPath ($names). '
        'Pass --project or set "swift.project" in ${SwiftProjectConfig.fileName}.',
      );
    }
    if (workspaces.length == 1) {
      return (
        kind: SwiftProjectKind.xcodeWorkspace,
        containerPath: workspaces.single,
      );
    }

    final xcodeProjects = _matchingBundleDirs(rootPath, entries, '.xcodeproj');
    if (xcodeProjects.length > 1) {
      final names = xcodeProjects.map(paths.basename).join(', ');
      throw XcrossError(
        'Multiple .xcodeproj directories found in $rootPath ($names). '
        'Pass --project or set "swift.project" in ${SwiftProjectConfig.fileName}.',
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
    final lowerName = name.toLowerCase();

    if (lowerName.endsWith('.xcworkspace')) {
      if (!fileSystem.directory(resolved).existsSync()) {
        throw XcrossError('$source: Xcode workspace not found at $resolved.');
      }
      return (kind: SwiftProjectKind.xcodeWorkspace, containerPath: resolved);
    }

    if (lowerName.endsWith('.xcodeproj')) {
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
    String directoryPath,
    List<FileSystemEntity> entries,
    String suffix,
  ) {
    final lowerSuffix = suffix.toLowerCase();
    final result = <String>[];
    for (final entity in entries) {
      if (entity is! Directory) continue;
      final name = paths.basename(entity.path);
      if (name.startsWith('.') || !name.toLowerCase().endsWith(lowerSuffix)) {
        continue;
      }
      result.add(paths.normalize(paths.join(directoryPath, name)));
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
        path: paths.normalize(paths.join(directoryPath, name)),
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
    required String? projectConfigPath,
    required SwiftProjectConfig? projectConfig,
    required SwiftBuildOptions options,
  }) {
    final manifestText = fileSystem.file(manifestPath).readAsStringSync();
    final manifest = SwiftPmManifestInfo.tryParseManifestFallback(manifestText);
    final extensionProducts = {
      for (final ext
          in projectConfig?.extensions ?? const <SwiftExtensionConfig>[])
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
        _nonEmpty(options.product) ?? projectConfig?.product ?? inferredProduct;
    final bundleId =
        _nonEmpty(options.bundleId) ??
        (product != null
            ? projectConfig?.tryResolveBundleId(product)
            : projectConfig?.bundleId);
    final appName =
        _nonEmpty(options.appName) ??
        product ??
        manifest?.name ??
        paths.basename(rootPath);

    return SwiftProject(
      root: rootPath,
      kind: SwiftProjectKind.swiftPackage,
      containerPath: manifestPath,
      projectConfigPath: projectConfigPath,
      projectConfig: projectConfig,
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
    required String? projectConfigPath,
    required SwiftProjectConfig? projectConfig,
    required String? scheme,
    required SwiftBuildOptions options,
  }) {
    final preferredProduct =
        _nonEmpty(options.product) ?? projectConfig?.product;
    final selection = resolveWorkspaceSelection(
      xcodeprojPath,
      kind: SwiftProjectKind.xcodeProject,
      requestedScheme: scheme,
      preferredProduct: preferredProduct,
    );
    final effectiveConfig =
        selection.scheme?.configurationFor(
          release: options.configuration == SwiftConfiguration.release,
        ) ??
        options.configuration.xcodeName;
    final metadata = _readXcodeprojMetadata(
      xcodeprojPath,
      configuration: effectiveConfig,
      preferredTargetName: selection.preferredTargetName,
    );
    final containerName = paths.basenameWithoutExtension(xcodeprojPath);
    final product =
        preferredProduct ?? metadata.productName ?? scheme ?? containerName;
    final bundleId =
        _nonEmpty(options.bundleId) ??
        projectConfig?.tryResolveBundleId(product) ??
        metadata.bundleId;
    final appName =
        _nonEmpty(options.appName) ?? metadata.productName ?? product;

    return SwiftProject(
      root: rootPath,
      kind: SwiftProjectKind.xcodeProject,
      containerPath: xcodeprojPath,
      projectConfigPath: projectConfigPath,
      projectConfig: projectConfig,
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
    required String? projectConfigPath,
    required SwiftProjectConfig? projectConfig,
    required String? scheme,
    required SwiftBuildOptions options,
  }) {
    final preferredProduct =
        _nonEmpty(options.product) ?? projectConfig?.product;
    final selection = resolveWorkspaceSelection(
      workspacePath,
      kind: SwiftProjectKind.xcodeWorkspace,
      requestedScheme: scheme,
      preferredProduct: preferredProduct,
    );
    final effectiveConfig =
        selection.scheme?.configurationFor(
          release: options.configuration == SwiftConfiguration.release,
        ) ??
        options.configuration.xcodeName;
    final chosenProject = selection.xcodeprojPath;
    final metadata = chosenProject == null
        ? (productName: null, bundleId: null, iosDeploymentTarget: null)
        : _readXcodeprojMetadata(
            chosenProject,
            configuration: effectiveConfig,
            preferredTargetName: selection.preferredTargetName,
          );
    final containerName = paths.basenameWithoutExtension(workspacePath);
    final product =
        preferredProduct ?? metadata.productName ?? scheme ?? containerName;
    final bundleId =
        _nonEmpty(options.bundleId) ??
        projectConfig?.tryResolveBundleId(product) ??
        metadata.bundleId;
    final appName =
        _nonEmpty(options.appName) ?? metadata.productName ?? product;

    return SwiftProject(
      root: rootPath,
      kind: SwiftProjectKind.xcodeWorkspace,
      containerPath: workspacePath,
      projectConfigPath: projectConfigPath,
      projectConfig: projectConfig,
      scheme: scheme,
      product: product,
      bundleId: bundleId,
      appName: appName,
      iosDeploymentTarget: metadata.iosDeploymentTarget,
    );
  }

  /// Resolves the primary `.xcodeproj` path, selected [Xcscheme], and target
  /// name hint for [containerPath] across `.xcodeproj` and `.xcworkspace`.
  ({String? xcodeprojPath, Xcscheme? scheme, String? preferredTargetName})
  resolveWorkspaceSelection(
    String containerPath, {
    required SwiftProjectKind kind,
    String? requestedScheme,
    String? preferredProduct,
  }) {
    final productNeedle = _nonEmpty(preferredProduct);
    final schemeNeedle = _nonEmpty(requestedScheme);

    if (kind == SwiftProjectKind.xcodeProject) {
      final schemes = _discoverUniqueSchemes([containerPath]);
      final selectedScheme = _selectScheme(schemes, wanted: schemeNeedle);
      return (
        xcodeprojPath: containerPath,
        scheme: selectedScheme,
        preferredTargetName:
            productNeedle ??
            _nonEmpty(selectedScheme?.runnableTargetName) ??
            schemeNeedle,
      );
    }

    final ws = XcworkspaceReader(fileSystem, paths).tryRead(containerPath);
    final referencedProjects = <String>[
      for (final candidate in ws?.xcodeprojPaths ?? const <String>[])
        if (!(paths.basename(candidate) == 'Pods.xcodeproj' &&
                paths.basename(paths.dirname(candidate)) == 'Pods') &&
            fileSystem.directory(candidate).existsSync())
          candidate,
    ];
    final schemes = _discoverUniqueSchemes([
      containerPath,
      ...referencedProjects,
    ]);
    final selectedScheme = _selectScheme(schemes, wanted: schemeNeedle);

    if (referencedProjects.isEmpty) {
      return (
        xcodeprojPath: null,
        scheme: selectedScheme,
        preferredTargetName:
            productNeedle ??
            _nonEmpty(selectedScheme?.runnableTargetName) ??
            schemeNeedle,
      );
    }

    final parsedProjects = <String, PbxProject?>{};
    PbxProject? parseProject(String projPath) => parsedProjects.putIfAbsent(
      paths.canonicalize(projPath),
      () => _pbxReader.parseFile(paths.join(projPath, 'project.pbxproj')),
    );

    if (productNeedle != null) {
      for (final project in referencedProjects) {
        final pbx = parseProject(project);
        if (pbx != null &&
            _selectXcodeTarget(pbx, preferredName: productNeedle) != null) {
          return (
            xcodeprojPath: project,
            scheme: selectedScheme,
            preferredTargetName: productNeedle,
          );
        }
      }
      final byBasename = _matchProjectByName(referencedProjects, productNeedle);
      if (byBasename != null) {
        return (
          xcodeprojPath: byBasename,
          scheme: selectedScheme,
          preferredTargetName: productNeedle,
        );
      }
    }

    if (selectedScheme != null) {
      final fromScheme = _resolveProjectFromScheme(
        selectedScheme,
        referencedProjects: referencedProjects,
        parseProject: parseProject,
      );
      if (fromScheme != null) {
        return (
          xcodeprojPath: fromScheme.xcodeprojPath,
          scheme: selectedScheme,
          preferredTargetName:
              productNeedle ?? fromScheme.targetName ?? schemeNeedle,
        );
      }
    }

    final bySchemeName = schemeNeedle == null
        ? null
        : _matchProjectByName(referencedProjects, schemeNeedle);
    if (bySchemeName != null) {
      return (
        xcodeprojPath: bySchemeName,
        scheme: selectedScheme,
        preferredTargetName:
            productNeedle ??
            _nonEmpty(selectedScheme?.runnableTargetName) ??
            schemeNeedle,
      );
    }

    if (referencedProjects.length == 1) {
      return (
        xcodeprojPath: referencedProjects.single,
        scheme: selectedScheme,
        preferredTargetName:
            productNeedle ??
            _nonEmpty(selectedScheme?.runnableTargetName) ??
            schemeNeedle,
      );
    }

    for (final project in referencedProjects) {
      final pbx = _pbxReader.parseFile(paths.join(project, 'project.pbxproj'));
      if (pbx?.applicationTarget != null) {
        return (
          xcodeprojPath: project,
          scheme: selectedScheme,
          preferredTargetName:
              productNeedle ??
              _nonEmpty(selectedScheme?.runnableTargetName) ??
              schemeNeedle,
        );
      }
    }

    return (
      xcodeprojPath: referencedProjects.first,
      scheme: selectedScheme,
      preferredTargetName:
          productNeedle ??
          _nonEmpty(selectedScheme?.runnableTargetName) ??
          schemeNeedle,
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
        if (pbx.productTypeOf(target) == PbxProductType.application &&
            (target.string('productName') == preferredName ||
                target.string('name') == preferredName)) {
          return target;
        }
      }
      for (final target in pbx.nativeTargets) {
        if (target.string('productName') == preferredName ||
            target.string('name') == preferredName) {
          return target;
        }
      }
    }
    return pbx.applicationTarget;
  }

  List<Xcscheme> _discoverUniqueSchemes(List<String> containerPaths) {
    final schemes = XcschemeReader(
      fileSystem,
      paths,
    ).discoverSchemes(containerPaths);
    final seen = <String>{};
    final unique = <Xcscheme>[];
    for (final scheme in schemes) {
      if (seen.add(scheme.name.toLowerCase())) {
        unique.add(scheme);
      }
    }
    return unique;
  }

  Xcscheme? _selectScheme(List<Xcscheme> schemes, {String? wanted}) {
    if (schemes.isEmpty) return null;
    if (wanted != null) {
      for (final scheme in schemes) {
        if (scheme.name == wanted) return scheme;
      }
      final lower = wanted.toLowerCase();
      for (final scheme in schemes) {
        if (scheme.name.toLowerCase() == lower) return scheme;
      }
      return null;
    }
    return schemes.length == 1 ? schemes.single : null;
  }

  ({String xcodeprojPath, String? targetName})? _resolveProjectFromScheme(
    Xcscheme scheme, {
    required List<String> referencedProjects,
    required PbxProject? Function(String projPath) parseProject,
  }) {
    final refs = <XcschemeBuildableReference>[
      ?scheme.launchAction?.runnable,
      for (final entry in scheme.buildAction.entries)
        if (entry.buildForRunning && entry.buildableReference != null)
          entry.buildableReference!,
    ];
    final byCanonical = <String, String>{
      for (final proj in referencedProjects) paths.canonicalize(proj): proj,
    };

    String? resolveContainer(XcschemeBuildableReference ref) {
      final resolved =
          ref.resolveContainerProjectPath(
            paths.dirname(scheme.containerPath),
            paths,
          ) ??
          (ref.referencedContainer == 'container:' &&
                  paths.extension(scheme.containerPath).toLowerCase() ==
                      '.xcodeproj'
              ? scheme.containerPath
              : null);
      if (resolved == null) return null;
      return byCanonical[paths.canonicalize(resolved)];
    }

    PbxObject? findTarget(PbxProject pbx, XcschemeBuildableReference ref) =>
        (ref.blueprintIdentifier != null
            ? pbx.targetById(ref.blueprintIdentifier!)
            : null) ??
        (ref.blueprintName != null
            ? pbx.targetByName(ref.blueprintName!)
            : null);

    for (final ref in refs) {
      final matchedProject = resolveContainer(ref);
      if (matchedProject != null) {
        final pbx = parseProject(matchedProject);
        if (pbx != null) {
          final target = findTarget(pbx, ref);
          if (target != null &&
              pbx.productTypeOf(target) == PbxProductType.application) {
            return (
              xcodeprojPath: matchedProject,
              targetName: target.string('name') ?? ref.blueprintName,
            );
          }
        }
        continue;
      }
      if (ref.blueprintIdentifier != null || ref.blueprintName != null) {
        for (final project in referencedProjects) {
          final pbx = parseProject(project);
          if (pbx == null) continue;
          final target = findTarget(pbx, ref);
          if (target != null &&
              pbx.productTypeOf(target) == PbxProductType.application) {
            return (
              xcodeprojPath: project,
              targetName: target.string('name') ?? ref.blueprintName,
            );
          }
        }
      }
    }

    final runnable = scheme.launchAction?.runnable;
    if (runnable != null) {
      final matchedProject = resolveContainer(runnable);
      if (matchedProject != null) {
        return (
          xcodeprojPath: matchedProject,
          targetName: runnable.blueprintName,
        );
      }
    }
    return null;
  }

  String? _matchProjectByName(List<String> projects, String name) {
    for (final project in projects) {
      if (paths.basenameWithoutExtension(project) == name) return project;
    }
    final lower = name.toLowerCase();
    for (final project in projects) {
      if (paths.basenameWithoutExtension(project).toLowerCase() == lower) {
        return project;
      }
    }
    return null;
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
