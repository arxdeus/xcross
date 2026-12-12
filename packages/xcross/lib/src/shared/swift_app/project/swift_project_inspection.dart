// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/apple/build_settings/xcconfig.dart';
import 'package:xcross/src/shared/apple/entitlements/entitlements_resolver.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/apple/xcodeproj/xcscheme_reader.dart';
import 'package:xcross/src/shared/apple/xcodeproj/xcworkspace_reader.dart';
import 'package:xcross/src/shared/flutter/project/project_inspection.dart';
import 'package:xcross/src/shared/inspect/plist_reader.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';
import 'package:xcross/src/shared/swift_app/project/swift_build_options.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project.dart';
import 'package:xcross/src/shared/swift_app/project/swift_project_discovery.dart';
import 'package:xcross/src/shared/swift_app/project/xtool_config.dart';

/// Reads a regular SwiftPM or Xcode iOS project's setup for `xcross inspect
/// project`. Never writes.
@internal
final class SwiftProjectInspector {
  SwiftProjectInspector({
    required this.fileSystem,
    required this.paths,
    required this.projectRoot,
    required this.pbxReader,
    void Function(String message)? logVerbose,
  }) : _logVerbose = logVerbose ?? _ignoreLog;

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final String projectRoot;
  final PbxProjectReader pbxReader;
  final void Function(String message) _logVerbose;

  static const _storeConfiguration = 'Release';
  static final _versionedManifestPattern = RegExp(
    r'^Package@swift-(.+)\.swift$',
  );
  static final _flavoredConfigPattern = RegExp(
    r'^(?:Debug|Profile|Release)-(.+)$',
    caseSensitive: false,
  );
  static final _keyName = RegExp(
    r'(api_?key|app_?id|client_?id|client_?token|secret)$',
    caseSensitive: false,
  );

  /// Whether [projectRoot] appears to hold a SwiftPM or Xcode project
  /// (`Package.swift`, `Package@swift-*.swift`, `xtool.yml`, `*.xcworkspace`,
  /// or `*.xcodeproj`).
  static bool hasSwiftProject(
    HostFileSystemInterface fileSystem,
    p.Context paths,
    String projectRoot,
  ) {
    final normalized = paths.normalize(projectRoot);
    final dir = fileSystem.directory(normalized);
    if (!dir.existsSync()) return false;
    if (fileSystem.file(paths.join(normalized, 'Package.swift')).existsSync() ||
        fileSystem
            .file(paths.join(normalized, XtoolConfig.fileName))
            .existsSync()) {
      return true;
    }
    final List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } on FileSystemException {
      return false;
    }
    for (final entity in entries) {
      final name = paths.basename(entity.path);
      if (entity is Directory) {
        if (!name.startsWith('.') &&
            (name.endsWith('.xcworkspace') || name.endsWith('.xcodeproj'))) {
          return true;
        }
      } else if (entity is File && _versionedManifestPattern.hasMatch(name)) {
        return true;
      }
    }
    return false;
  }

  static void _ignoreLog(String _) {}

  String _rel(String path) =>
      paths.relative(path, from: projectRoot).replaceAll(r'\', '/');

  ProjectInspection inspect() {
    final SwiftProject project;
    try {
      project = SwiftProjectDiscovery(fileSystem, paths).discover(
        projectRoot,
        options: const SwiftBuildOptions(
          configuration: SwiftConfiguration.release,
        ),
      );
    } on Object catch (error) {
      return ProjectInspection(
        projectRoot: projectRoot,
        bundleId: null,
        teamId: null,
        version: null,
        build: null,
        groups: [
          InspectGroup('app', 'App', [
            InspectItem(
              id: 'swift_project',
              label: 'Swift project',
              value: null,
              status: InspectStatus.error,
              code: 'project.invalid_swift_project',
              message: '$error',
            ),
          ]),
        ],
      );
    }

    return switch (project.kind) {
      SwiftProjectKind.swiftPackage => _inspectSwiftPackage(project),
      SwiftProjectKind.xcodeProject ||
      SwiftProjectKind.xcodeWorkspace => _inspectXcode(project),
    };
  }

  // --------------------------------------------------------------- SwiftPM

  ProjectInspection _inspectSwiftPackage(SwiftProject project) {
    final containerRel = _rel(project.containerPath);
    final xtoolRel = project.xtoolConfigPath == null
        ? null
        : _rel(project.xtoolConfigPath!);
    final manifest = project.manifestInfo;
    final appGroup = <InspectItem>[
      InspectItem(
        id: 'swift_project',
        label: 'Project',
        value: 'SwiftPM (${manifest?.name ?? paths.basename(project.root)})',
        path: containerRel,
      ),
    ];

    final product = project.product;
    if (product != null) {
      appGroup.add(
        InspectItem(
          id: 'product',
          label: 'Product',
          value: product,
          path: project.xtoolConfig?.product != null ? xtoolRel : containerRel,
        ),
      );
    } else if (manifest == null ||
        (manifest.products.isEmpty && manifest.executableTargets.isEmpty)) {
      appGroup.add(
        InspectItem(
          id: 'product',
          label: 'Product',
          value: null,
          path: containerRel,
          status: InspectStatus.error,
          code: 'product.missing',
          message:
              'No library or executable products declared in Package.swift.',
        ),
      );
    } else {
      appGroup.add(
        InspectItem(
          id: 'product',
          label: 'Product',
          value: manifest.products.map((p) => p.name).join(', '),
          path: containerRel,
          status: InspectStatus.warning,
          code: 'product.ambiguous',
          message:
              'Multiple products declared; set "product:" in xtool.yml or '
              'pass --product.',
        ),
      );
    }

    final bundleId = project.bundleId;
    if (bundleId != null) {
      appGroup.add(
        InspectItem(
          id: 'bundle_id',
          label: 'Bundle ID',
          value: bundleId,
          path: xtoolRel ?? containerRel,
        ),
      );
    } else {
      appGroup.add(
        InspectItem(
          id: 'bundle_id',
          label: 'Bundle ID',
          value: null,
          path: xtoolRel ?? containerRel,
          status: InspectStatus.warning,
          code: 'bundle_id.missing',
          message:
              'No bundleID or orgID in xtool.yml; builds fall back to '
              'com.example.<product>.',
        ),
      );
    }

    for (final ext
        in project.xtoolConfig?.extensions ?? const <XtoolExtensionConfig>[]) {
      final extBundleId =
          ext.bundleID ??
          (bundleId == null ? null : '$bundleId.${ext.product}');
      final hasPrefix =
          bundleId != null &&
          extBundleId != null &&
          extBundleId.startsWith('$bundleId.');
      final InspectStatus status;
      final String? code;
      final String? message;
      if (extBundleId == null) {
        status = InspectStatus.warning;
        code = 'bundle_id.missing';
        message = 'Extension bundle ID depends on the parent app bundle ID.';
      } else if (!hasPrefix) {
        status = InspectStatus.error;
        code = 'bundle_id.target_outside';
        message =
            'Must start with $bundleId. or the App Store rejects the upload.';
      } else {
        status = InspectStatus.ok;
        code = null;
        message = null;
      }
      appGroup.add(
        InspectItem(
          id: 'target_${_slug(ext.product)}',
          label: '${ext.product} bundle ID',
          value: extBundleId,
          path: xtoolRel,
          status: status,
          code: code,
          message: message,
        ),
      );
      final extInfoPath = _resolveProjectRelative(ext.infoPath);
      if (!fileSystem.file(extInfoPath).existsSync()) {
        appGroup.add(
          InspectItem(
            id: 'ext_info_${_slug(ext.product)}',
            label: '${ext.product} Info.plist',
            value: null,
            path: _rel(extInfoPath),
            status: InspectStatus.error,
            code: 'info_plist.missing',
            message:
                'Declared in xtool.yml but ${_rel(extInfoPath)} is missing.',
          ),
        );
      }
    }

    appGroup.add(
      const InspectItem(
        id: 'team_id',
        label: 'Team ID',
        value: null,
        status: InspectStatus.info,
        message:
            'Not set in SwiftPM project; the signing account in use decides.',
      ),
    );

    final minOs = project.iosDeploymentTarget;
    appGroup.add(
      InspectItem(
        id: 'deployment_target',
        label: 'Minimum iOS',
        value: minOs,
        path: containerRel,
        status: minOs == null ? InspectStatus.info : InspectStatus.ok,
        message: minOs == null
            ? 'Not set in Package.swift; defaults to iOS 16.0.'
            : null,
      ),
    );

    Map<String, Object?>? info;
    String? infoRel;
    if (project.xtoolConfig?.infoPath case final rawInfoPath?) {
      final infoPath = _resolveProjectRelative(rawInfoPath);
      infoRel = _rel(infoPath);
      final infoResult = _readPlistFile(infoPath);
      info = infoResult.values;
      if (!infoResult.exists) {
        appGroup.add(
          InspectItem(
            id: 'info_plist',
            label: 'Info.plist',
            value: null,
            path: infoRel,
            status: InspectStatus.error,
            code: 'info_plist.missing',
            message:
                'Declared in xtool.yml (infoPath) but file does not exist.',
          ),
        );
      } else if (info == null) {
        appGroup.add(
          InspectItem(
            id: 'info_plist',
            label: 'Info.plist',
            value: null,
            path: infoRel,
            status: InspectStatus.error,
            code: 'info_plist.unreadable',
            message: '$infoRel exists but could not be parsed as a plist.',
          ),
        );
      } else {
        final infoBundleItem = _inspectInfoBundleId(
          info: info,
          infoRel: infoRel,
          bundleId: bundleId,
          overriddenByXtool: project.xtoolConfig?.bundleID != null,
        );
        if (infoBundleItem != null) appGroup.add(infoBundleItem);
      }
    }

    final version = _nonVariableString(info?['CFBundleShortVersionString']);
    final buildLabel = _nonVariableString(info?['CFBundleVersion']);
    final buildInt = buildLabel == null ? null : int.tryParse(buildLabel);
    appGroup.add(
      InspectItem(
        id: 'version',
        label: 'Version',
        value: version == null ? null : '$version (${buildLabel ?? '1'})',
        path: infoRel ?? containerRel,
        status: version == null ? InspectStatus.info : InspectStatus.ok,
        message: version == null
            ? 'Not set explicitly; builds default to 1.0 (1).'
            : null,
      ),
    );

    final pushResult = _inspectPush(
      project: null,
      app: null,
      storeConfig: _storeConfiguration,
      buildVariables: const {},
      info: info,
      infoRel: infoRel,
      explicitEntitlementsPath: project.xtoolConfig?.entitlementsPath == null
          ? null
          : _resolveProjectRelative(project.xtoolConfig!.entitlementsPath!),
      appName: project.appName ?? product ?? paths.basename(project.root),
      entitlementsRequired: project.xtoolConfig?.entitlementsPath != null,
    );
    if (pushResult.corruptEntitlementsItem case final corrupt?) {
      appGroup.add(corrupt);
    }

    return ProjectInspection(
      projectRoot: projectRoot,
      bundleId: bundleId,
      teamId: null,
      version: version,
      build: buildInt,
      groups: [
        InspectGroup('app', 'App', appGroup),
        ?pushResult.group,
        ?_otherKeys(info, infoRel),
      ],
    );
  }

  // ----------------------------------------------------------------- Xcode

  ProjectInspection _inspectXcode(SwiftProject project) {
    final containerRel = _rel(project.containerPath);
    final kindLabel = project.kind == SwiftProjectKind.xcodeWorkspace
        ? 'Xcode workspace (${paths.basename(project.containerPath)})'
        : 'Xcode project (${paths.basename(project.containerPath)})';
    final appGroup = <InspectItem>[
      InspectItem(
        id: 'swift_project',
        label: 'Project',
        value: kindLabel,
        path: containerRel,
      ),
    ];

    final xcodeprojPath = _resolveXcodeprojPath(project);
    final pbxPath = xcodeprojPath == null
        ? null
        : paths.join(xcodeprojPath, 'project.pbxproj');
    final pbx = pbxPath == null ? null : pbxReader.parseFile(pbxPath);
    final pbxRel = pbxPath == null ? containerRel : _rel(pbxPath);
    final app = pbx == null
        ? null
        : _selectAppTarget(
            pbx,
            preferredName: project.product ?? project.scheme,
          );

    if (pbx == null || app == null) {
      appGroup.add(
        InspectItem(
          id: 'ios_project',
          label: 'iOS project',
          value: null,
          path: pbxRel,
          status: InspectStatus.error,
          code: 'project.no_ios_app',
          message: xcodeprojPath == null
              ? '$containerRel references no readable .xcodeproj.'
              : '$pbxRel has no app target or could not be read.',
        ),
      );
      return ProjectInspection(
        projectRoot: projectRoot,
        bundleId: project.bundleId,
        teamId: null,
        version: null,
        build: null,
        groups: [InspectGroup('app', 'App', appGroup)],
      );
    }

    final schemeConfig = _preferredSchemeArchiveConfig(
      project,
      xcodeprojPath: xcodeprojPath,
    );
    final configNames = _configurationNames(pbx, app);
    final storeConfig = _preferredStoreConfig(
      configNames,
      schemeConfiguration: schemeConfig,
    );
    final effectiveConfigs = _effectiveConfigurations(
      pbx,
      xcodeprojPath: xcodeprojPath!,
      target: app,
      configNames: configNames.isEmpty ? [storeConfig] : configNames,
    );
    final storeSettings =
        effectiveConfigs[storeConfig] ??
        _resolvedConfigSettings(
          pbx,
          xcodeprojPath: xcodeprojPath,
          target: app,
          configuration: storeConfig,
        );

    final productName =
        _nonVariableString(storeSettings['PRODUCT_NAME']) ??
        project.product ??
        _string(app.string('productName')) ??
        _string(app.string('name'));
    final xtoolBundleId = project.xtoolConfig?.tryResolveBundleId(
      productName ?? '',
    );

    final String? bundleId;
    if (xtoolBundleId != null) {
      bundleId = xtoolBundleId;
      appGroup.add(
        InspectItem(
          id: 'bundle_id',
          label: 'Bundle ID',
          value: bundleId,
          path: project.xtoolConfigPath == null
              ? pbxRel
              : _rel(project.xtoolConfigPath!),
          message: 'Set in xtool.yml.',
        ),
      );
    } else {
      final bundleResult = _inspectBundleId(
        effectiveConfigs: effectiveConfigs,
        storeConfig: storeConfig,
        pbxRel: pbxRel,
      );
      bundleId = bundleResult.bundleId;
      appGroup.add(bundleResult.item);
    }

    if (bundleId != null) {
      appGroup.addAll(
        _inspectOtherTargets(
          pbx: pbx,
          xcodeprojPath: xcodeprojPath,
          app: app,
          bundleId: bundleId,
          storeConfig: storeConfig,
          pbxRel: pbxRel,
        ),
      );
    }

    final infoPath = _resolveXcodeInfoPlistPath(
      project: project,
      pbx: pbx,
      storeSettings: storeSettings,
    );
    final infoRel = infoPath == null ? null : _rel(infoPath);
    final infoResult = infoPath == null ? null : _readPlistFile(infoPath);
    final info = infoResult?.values;
    final infoExists = infoResult?.exists ?? false;
    final infoCorrupt = infoExists && info == null;
    final generatesPlist = pbx.generatesInfoPlist(
      app,
      configuration: storeConfig,
    );

    if (infoPath != null &&
        !infoExists &&
        project.xtoolConfig?.infoPath != null) {
      appGroup.add(
        InspectItem(
          id: 'info_plist',
          label: 'Info.plist',
          value: null,
          path: infoRel,
          status: InspectStatus.error,
          code: 'info_plist.missing',
          message: 'Declared in xtool.yml (infoPath) but file does not exist.',
        ),
      );
    } else if (infoPath != null && !infoExists && !generatesPlist) {
      appGroup.add(
        InspectItem(
          id: 'info_plist',
          label: 'Info.plist',
          value: null,
          path: infoRel,
          status: InspectStatus.warning,
          code: 'info_plist.missing',
          message: 'INFOPLIST_FILE points to missing $infoRel.',
        ),
      );
    } else if (infoCorrupt) {
      appGroup.add(
        InspectItem(
          id: 'info_plist',
          label: 'Info.plist',
          value: null,
          path: infoRel,
          status: InspectStatus.error,
          code: 'info_plist.unreadable',
          message: '$infoRel exists but could not be parsed as a plist.',
        ),
      );
    }

    if (infoRel != null) {
      final infoBundleItem = _inspectInfoBundleId(
        info: info,
        infoRel: infoRel,
        bundleId: bundleId,
        overriddenByXtool: project.xtoolConfig?.bundleID != null,
      );
      if (infoBundleItem != null) appGroup.add(infoBundleItem);
    }

    final signingResult = _inspectSigning(
      effectiveConfigs: effectiveConfigs,
      storeConfig: storeConfig,
      storeSettings: storeSettings,
      pbxRel: pbxRel,
    );
    final teamId = signingResult.teamId;
    appGroup.addAll(signingResult.items);

    appGroup.add(
      _inspectDeploymentTarget(storeSettings: storeSettings, pbxRel: pbxRel),
    );

    final shortVersion =
        _nonVariableString(info?['CFBundleShortVersionString']) ??
        _nonVariableString(storeSettings['MARKETING_VERSION']);
    final buildLabel =
        _nonVariableString(info?['CFBundleVersion']) ??
        _nonVariableString(storeSettings['CURRENT_PROJECT_VERSION']);
    final buildInt = buildLabel == null ? null : int.tryParse(buildLabel);
    appGroup.add(
      InspectItem(
        id: 'version',
        label: 'Version',
        value: shortVersion == null
            ? null
            : '$shortVersion (${buildLabel ?? '1'})',
        path: _nonVariableString(info?['CFBundleShortVersionString']) != null
            ? (infoRel ?? pbxRel)
            : pbxRel,
        status: shortVersion == null ? InspectStatus.info : InspectStatus.ok,
        message: shortVersion == null
            ? 'Not set explicitly; builds default to 1.0 (1).'
            : null,
      ),
    );

    final pushResult = _inspectPush(
      project: pbx,
      app: app,
      storeConfig: storeConfig,
      buildVariables: storeSettings,
      info: info,
      infoRel: infoRel,
      explicitEntitlementsPath: project.xtoolConfig?.entitlementsPath == null
          ? null
          : _resolveProjectRelative(project.xtoolConfig!.entitlementsPath!),
      appName: productName ?? project.appName ?? 'App',
      entitlementsRequired: project.xtoolConfig?.entitlementsPath != null,
    );
    if (pushResult.corruptEntitlementsItem case final corrupt?) {
      appGroup.add(corrupt);
    }

    return ProjectInspection(
      projectRoot: projectRoot,
      bundleId: bundleId,
      teamId: teamId,
      version: shortVersion,
      build: buildInt,
      groups: [
        InspectGroup('app', 'App', appGroup),
        ?pushResult.group,
        ?_otherKeys(info, infoRel),
      ],
    );
  }

  String? _resolveXcodeprojPath(SwiftProject project) {
    if (project.kind == SwiftProjectKind.xcodeProject) {
      return project.containerPath;
    }
    final ws = XcworkspaceReader(
      fileSystem,
      paths,
    ).tryRead(project.containerPath);
    if (ws == null || ws.xcodeprojPaths.isEmpty) return null;
    final preferred = project.product ?? project.scheme;
    if (preferred != null) {
      for (final candidate in ws.xcodeprojPaths) {
        if (paths.basenameWithoutExtension(candidate) == preferred) {
          return candidate;
        }
      }
    }
    for (final candidate in ws.xcodeprojPaths) {
      final parsed = pbxReader.parseFile(
        paths.join(candidate, 'project.pbxproj'),
      );
      if (parsed?.applicationTarget != null) return candidate;
    }
    return ws.xcodeprojPaths.first;
  }

  String? _preferredSchemeArchiveConfig(
    SwiftProject project, {
    required String? xcodeprojPath,
  }) {
    final schemes = XcschemeReader(
      fileSystem,
      paths,
    ).discoverSchemes([project.containerPath, ?xcodeprojPath]);
    if (schemes.isEmpty) return null;
    final wanted = project.scheme;
    if (wanted != null && wanted.trim().isNotEmpty) {
      final needle = wanted.trim();
      for (final scheme in schemes) {
        if (scheme.name == needle) {
          return scheme.archiveAction?.buildConfiguration;
        }
      }
      for (final scheme in schemes) {
        if (scheme.name.toLowerCase() == needle.toLowerCase()) {
          return scheme.archiveAction?.buildConfiguration;
        }
      }
    }
    if (schemes.length == 1) {
      return schemes.single.archiveAction?.buildConfiguration;
    }
    return null;
  }

  PbxObject? _selectAppTarget(PbxProject pbx, {String? preferredName}) {
    if (preferredName != null) {
      for (final target in pbx.allNativeTargets) {
        if (pbx.productTypeOf(target) == PbxProductType.application &&
            (target.string('productName') == preferredName ||
                target.string('name') == preferredName)) {
          return target;
        }
      }
    }
    return pbx.applicationTarget;
  }

  Map<String, Map<String, String>> _effectiveConfigurations(
    PbxProject pbx, {
    required String xcodeprojPath,
    required PbxObject target,
    required List<String> configNames,
  }) => {
    for (final name in configNames)
      name: _resolvedConfigSettings(
        pbx,
        xcodeprojPath: xcodeprojPath,
        target: target,
        configuration: name,
      ),
  };

  Map<String, String> _resolvedConfigSettings(
    PbxProject pbx, {
    required String xcodeprojPath,
    required PbxObject target,
    required String configuration,
  }) {
    final xcconfigResolver = XcconfigResolver(fileSystem, paths);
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
          values = xcconfigResolver.readFilesSync(
            [xcconfig],
            configuration: resolvedConfig,
            defaults: values,
          );
        } on FormatException catch (error) {
          _logVerbose('Could not parse xcconfig ${_rel(xcconfig)}: $error');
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

    final expanded = <String, String>{};
    for (final key in values.keys) {
      final raw = values[key]!;
      try {
        expanded[key] = expandBuildSettings(
          raw,
          values,
          preserveUnknown: true,
        ).trim();
      } on FormatException {
        expanded[key] = raw.trim();
      }
    }
    return expanded;
  }

  ({String? bundleId, InspectItem item}) _inspectBundleId({
    required Map<String, Map<String, String>> effectiveConfigs,
    required String storeConfig,
    required String pbxRel,
  }) {
    final ids = {
      for (final MapEntry(:key, :value) in effectiveConfigs.entries)
        key: _string(value['PRODUCT_BUNDLE_IDENTIFIER']),
    };
    final storeBundleId = ids[storeConfig];
    final bundleId = storeBundleId ?? ids.values.nonNulls.firstOrNull;
    final distinct = ids.values.nonNulls.toSet();

    final idsByFlavor = <String, Set<String?>>{};
    for (final MapEntry(:key, :value) in ids.entries) {
      idsByFlavor.putIfAbsent(_flavorOf(key), () => <String?>{}).add(value);
    }
    final hasFlavorMismatch = idsByFlavor.values.any((set) => set.length > 1);
    final hasMultipleFlavors = idsByFlavor.length > 1 && distinct.length > 1;
    final usesVariable = bundleId != null && _hasBuildVariable(bundleId);

    final InspectStatus status;
    final String? code;
    final String message;

    if (bundleId == null) {
      status = InspectStatus.error;
      code = 'bundle_id.missing';
      message = 'The app target has no PRODUCT_BUNDLE_IDENTIFIER.';
    } else if (storeBundleId == null || hasFlavorMismatch) {
      status = InspectStatus.error;
      code = 'bundle_id.configs_differ';
      message =
          'The configurations use different IDs: '
          '${_formatConfigValues(ids)}. '
          'The App Store build uses $storeConfig.';
    } else if (usesVariable) {
      status = InspectStatus.warning;
      code = 'bundle_id.variable';
      message = 'Set through a build variable; check the .xcconfig files.';
    } else if (hasMultipleFlavors) {
      final summary = [
        for (final MapEntry(:key, :value) in idsByFlavor.entries)
          '${key.isEmpty ? 'default' : key} ${value.single ?? '(unset)'}',
      ].join(', ');
      status = InspectStatus.ok;
      code = null;
      message = 'Flavors use distinct IDs: $summary.';
    } else {
      status = InspectStatus.ok;
      code = null;
      message = '${effectiveConfigs.keys.join(', ')} agree.';
    }

    return (
      bundleId: bundleId,
      item: InspectItem(
        id: 'bundle_id',
        label: 'Bundle ID',
        value: bundleId,
        path: pbxRel,
        status: status,
        code: code,
        message: message,
      ),
    );
  }

  List<InspectItem> _inspectOtherTargets({
    required PbxProject pbx,
    required String xcodeprojPath,
    required PbxObject app,
    required String bundleId,
    required String storeConfig,
    required String pbxRel,
  }) {
    final items = <InspectItem>[];
    final appUsesVariable = _hasBuildVariable(bundleId);

    for (final target in pbx.allNativeTargets) {
      if (target.id == app.id) continue;
      final name = target.string('name') ?? target.id;
      final settings = _resolvedConfigSettings(
        pbx,
        xcodeprojPath: xcodeprojPath,
        target: target,
        configuration: storeConfig,
      );
      final id = _string(settings['PRODUCT_BUNDLE_IDENTIFIER']);
      if (id == null) continue;

      final productType = pbx.productTypeOf(target);
      final isExtension = productType == PbxProductType.appExtension;
      final isTest =
          productType == PbxProductType.unitTest ||
          productType == PbxProductType.uiTest;

      final InspectStatus status;
      final String? code;
      final String? message;

      if (!isExtension && !isTest) {
        status = InspectStatus.info;
        code = null;
        message = null;
      } else if (appUsesVariable || _hasBuildVariable(id)) {
        status = InspectStatus.info;
        code = null;
        message = 'Set through a build variable; check the .xcconfig files.';
      } else if (id.startsWith('$bundleId.')) {
        status = InspectStatus.ok;
        code = null;
        message = null;
      } else if (isTest) {
        status = InspectStatus.warning;
        code = 'bundle_id.target_outside';
        message = 'Usually $bundleId.$name; it does not affect the App Store.';
      } else {
        status = InspectStatus.error;
        code = 'bundle_id.target_outside';
        message =
            'Must start with $bundleId. or the App Store rejects the upload.';
      }

      items.add(
        InspectItem(
          id: 'target_${_slug(name)}',
          label: '$name bundle ID',
          value: id,
          path: pbxRel,
          status: status,
          code: code,
          message: message,
        ),
      );
    }

    return items;
  }

  InspectItem? _inspectInfoBundleId({
    required Map<String, Object?>? info,
    required String infoRel,
    required String? bundleId,
    required bool overriddenByXtool,
  }) {
    if (overriddenByXtool) return null;
    final infoId = _string(info?['CFBundleIdentifier']);
    final isHardCoded = infoId != null && !_hasBuildVariable(infoId);
    final differsFromProject =
        bundleId != null && !_hasBuildVariable(bundleId) && infoId != bundleId;
    if (!isHardCoded || !differsFromProject) return null;

    return InspectItem(
      id: 'info_bundle_id',
      label: 'Info.plist bundle ID',
      value: infoId,
      path: infoRel,
      status: InspectStatus.error,
      code: 'bundle_id.info_plist',
      message:
          'Info.plist hard-codes $infoId; the project uses $bundleId. '
          r'Set it to $(PRODUCT_BUNDLE_IDENTIFIER).',
    );
  }

  ({String? teamId, List<InspectItem> items}) _inspectSigning({
    required Map<String, Map<String, String>> effectiveConfigs,
    required String storeConfig,
    required Map<String, String> storeSettings,
    required String pbxRel,
  }) {
    final teams = {
      for (final MapEntry(:key, :value) in effectiveConfigs.entries)
        key: _nonVariableString(value['DEVELOPMENT_TEAM']),
    };
    final teamId = teams[storeConfig] ?? teams.values.nonNulls.firstOrNull;
    final teamSet = teams.values.toSet();

    final InspectStatus teamStatus;
    final String? teamCode;
    final String? teamMessage;
    if (teamId == null) {
      teamStatus = InspectStatus.info;
      teamCode = null;
      teamMessage =
          'Not set in the project; the signing account in use decides.';
    } else if (teamSet.length > 1) {
      teamStatus = InspectStatus.warning;
      teamCode = 'team.configs_differ';
      teamMessage =
          'The configurations use different teams: '
          '${_formatConfigValues(teams)}.';
    } else {
      teamStatus = InspectStatus.ok;
      teamCode = null;
      teamMessage = null;
    }

    final style = _nonVariableString(
      storeSettings['CODE_SIGN_STYLE'] ??
          effectiveConfigs.values
              .map((config) => config['CODE_SIGN_STYLE'])
              .nonNulls
              .firstOrNull,
    );
    final signingMessage = style == 'Manual'
        ? 'Manual in Xcode; xcross signs with its own profiles either way.'
        : null;

    return (
      teamId: teamId,
      items: [
        InspectItem(
          id: 'team_id',
          label: 'Team ID',
          value: teamId,
          path: pbxRel,
          status: teamStatus,
          code: teamCode,
          message: teamMessage,
        ),
        InspectItem(
          id: 'signing',
          label: 'Signing',
          value: style ?? 'Automatic',
          path: pbxRel,
          status: InspectStatus.info,
          message: signingMessage,
        ),
      ],
    );
  }

  InspectItem _inspectDeploymentTarget({
    required Map<String, String> storeSettings,
    required String pbxRel,
  }) {
    final target = _string(storeSettings['IPHONEOS_DEPLOYMENT_TARGET']);
    final isVariable = target != null && _hasBuildVariable(target);

    final InspectStatus status;
    final String? code;
    final String? message;

    if (target == null) {
      status = InspectStatus.warning;
      code = null;
      message = 'IPHONEOS_DEPLOYMENT_TARGET is not set.';
    } else if (isVariable) {
      status = InspectStatus.warning;
      code = 'deployment_target.variable';
      message = 'Set through a build variable; check the .xcconfig files.';
    } else {
      status = InspectStatus.ok;
      code = null;
      message = null;
    }

    return InspectItem(
      id: 'deployment_target',
      label: 'Minimum iOS',
      value: target,
      path: pbxRel,
      status: status,
      code: code,
      message: message,
    );
  }

  // ------------------------------------------------------------------ push

  ({InspectGroup? group, InspectItem? corruptEntitlementsItem}) _inspectPush({
    required PbxProject? project,
    required PbxObject? app,
    required String storeConfig,
    required Map<String, String> buildVariables,
    required Map<String, Object?>? info,
    required String? infoRel,
    required String? explicitEntitlementsPath,
    required String appName,
    required bool entitlementsRequired,
  }) {
    final resolver = EntitlementsResolver(
      fileSystem,
      paths: paths,
      warn: _logVerbose,
    );
    final declaredSetting = project == null || app == null
        ? null
        : resolver.declaredSetting(project, app, configuration: storeConfig);

    String? entitlementsPath;
    var unresolvedEntitlementsSetting = false;
    if (explicitEntitlementsPath != null) {
      entitlementsPath = explicitEntitlementsPath;
    } else if (declaredSetting != null) {
      entitlementsPath = resolver.declaredPath(
        project!,
        declaredSetting,
        expand: (value) => _expandBuildSetting(value, buildVariables),
        subject: app!.string('name') ?? appName,
      );
      unresolvedEntitlementsSetting = entitlementsPath == null;
    } else {
      entitlementsPath = resolver.search(projectRoot, appName);
    }

    final entitlementsResult = entitlementsPath == null
        ? null
        : _readPlistFile(entitlementsPath);
    final entitlementsExists = entitlementsResult?.exists ?? false;
    final declared = entitlementsResult?.values;
    final entitlementsCorrupt = entitlementsExists && declared == null;
    final entitlementsRel = entitlementsPath != null && entitlementsExists
        ? _rel(entitlementsPath)
        : (entitlementsPath != null && entitlementsRequired
              ? _rel(entitlementsPath)
              : null);

    final aps = _string(declared?['aps-environment']);
    final modes = info?['UIBackgroundModes'];
    final remote = modes is List && modes.contains('remote-notification');

    if (aps == null && !remote) {
      if (entitlementsRequired && !entitlementsExists) {
        return (
          group: null,
          corruptEntitlementsItem: InspectItem(
            id: 'entitlements',
            label: 'Entitlements',
            value: null,
            path: entitlementsRel,
            status: InspectStatus.error,
            code: 'entitlements.missing',
            message:
                'Declared in xtool.yml (entitlementsPath) but $entitlementsRel '
                'does not exist.',
          ),
        );
      }
      final corruptItem = entitlementsCorrupt
          ? InspectItem(
              id: 'entitlements',
              label: 'Entitlements',
              value: null,
              path: entitlementsRel,
              status: InspectStatus.error,
              code: 'entitlements.unreadable',
              message:
                  '$entitlementsRel exists but could not be parsed as a plist.',
            )
          : null;
      return (group: null, corruptEntitlementsItem: corruptItem);
    }

    final InspectItem apsItem;
    if (entitlementsCorrupt) {
      apsItem = InspectItem(
        id: 'aps_environment',
        label: 'Push entitlement',
        value: null,
        path: entitlementsRel,
        status: InspectStatus.error,
        code: 'push.entitlements_unreadable',
        message: '$entitlementsRel exists but could not be parsed as a plist.',
      );
    } else if (unresolvedEntitlementsSetting) {
      apsItem = InspectItem(
        id: 'aps_environment',
        label: 'Push entitlement',
        value: declaredSetting,
        status: InspectStatus.warning,
        code: 'push.entitlements_variable',
        message:
            'CODE_SIGN_ENTITLEMENTS ($declaredSetting) uses an unknown build '
            'setting; check the .xcconfig files.',
      );
    } else if (aps == null) {
      apsItem = InspectItem(
        id: 'aps_environment',
        label: 'Push entitlement',
        value: null,
        path: entitlementsRel,
        status: InspectStatus.error,
        code: 'push.no_entitlement',
        message:
            'aps-environment is not in the app entitlements; the iPhone gets '
            'no push token.',
      );
    } else {
      final devNote = aps == 'development'
          ? 'App Store and TestFlight builds use production; xcross sets it '
                'when it signs for the store.'
          : null;
      apsItem = InspectItem(
        id: 'aps_environment',
        label: 'Push entitlement',
        value: aps,
        path: entitlementsRel,
        message: devNote,
      );
    }

    final backgroundMessage = remote
        ? null
        : 'UIBackgroundModes has no remote-notification: silent pushes do '
              'not wake the app (visible notifications still arrive).';

    return (
      group: InspectGroup('push', 'Push notifications', [
        apsItem,
        if (infoRel != null || remote)
          InspectItem(
            id: 'background_mode',
            label: 'Background notifications',
            value: remote ? 'remote-notification' : null,
            path: infoRel,
            status: remote ? InspectStatus.ok : InspectStatus.info,
            message: backgroundMessage,
          ),
      ]),
      corruptEntitlementsItem: null,
    );
  }

  // ------------------------------------------------------------ other keys

  InspectGroup? _otherKeys(Map<String, Object?>? info, String? infoRel) {
    if (info == null || infoRel == null) return null;
    final items = <InspectItem>[];
    for (final MapEntry(:key, :value) in info.entries) {
      if (value is! String || !_keyName.hasMatch(key)) continue;
      if (key.startsWith('CF') || key.startsWith('NS')) continue;
      final empty = value.trim().isEmpty;
      final secret = RegExp(
        'key|token|secret',
        caseSensitive: false,
      ).hasMatch(key);
      items.add(
        InspectItem(
          id: 'info_${_slug(key)}',
          label: key,
          value: empty ? null : value,
          path: infoRel,
          secret: secret,
          status: empty ? InspectStatus.warning : InspectStatus.info,
          code: empty ? 'keys.empty' : null,
          message: empty ? 'Empty in Info.plist.' : null,
        ),
      );
    }
    return items.isEmpty ? null : InspectGroup('keys', 'Other keys', items);
  }

  // --------------------------------------------------------------- helpers

  String _resolveProjectRelative(String rawPath) {
    if (paths.isAbsolute(rawPath)) return paths.normalize(rawPath);
    return paths.normalize(
      paths.joinAll([
        projectRoot,
        ...SwiftBuildHelpers.splitMixedPath(rawPath),
      ]),
    );
  }

  String? _resolveXcodeInfoPlistPath({
    required SwiftProject project,
    required PbxProject pbx,
    required Map<String, String> storeSettings,
  }) {
    if (project.xtoolConfig?.infoPath case final xtoolInfo?) {
      return _resolveProjectRelative(xtoolInfo);
    }
    final configured = _string(storeSettings['INFOPLIST_FILE']);
    if (configured == null || _hasBuildVariable(configured)) return null;
    return paths.isAbsolute(configured)
        ? paths.normalize(configured)
        : paths.normalize(
            paths.joinAll([
              pbx.projectDirectory,
              ...SwiftBuildHelpers.splitMixedPath(configured),
            ]),
          );
  }

  ({bool exists, Map<String, Object?>? values}) _readPlistFile(String path) {
    final file = fileSystem.file(path);
    if (!file.existsSync()) return (exists: false, values: null);
    final Uint8List bytes;
    try {
      bytes = file.readAsBytesSync();
    } on Object catch (error) {
      _logVerbose('Could not read plist ${_rel(path)}: $error');
      return (exists: true, values: null);
    }
    String? parseError;
    final parsed = readPlist(
      bytes,
      logVerbose: (detail) => parseError = detail,
    );
    if (parsed == null) {
      final detail = parseError == null ? '' : ': $parseError';
      _logVerbose('Could not parse plist ${_rel(path)}$detail');
      return (exists: true, values: null);
    }
    final dictionary = parsed.dictionary;
    if (dictionary == null) {
      _logVerbose('Plist ${_rel(path)} root object is not a dictionary.');
      return (exists: true, values: null);
    }
    return (exists: true, values: dictionary);
  }

  String _expandBuildSetting(String value, Map<String, String> variables) {
    try {
      return expandBuildSettings(value, variables, preserveUnknown: true);
    } on FormatException catch (error) {
      _logVerbose('Could not expand build setting "$value": $error');
      return value;
    }
  }

  static List<String> _configurationNames(
    PbxProject project,
    PbxObject target,
  ) {
    final targetNames = _listConfigNames(
      project,
      target.string('buildConfigurationList'),
    );
    if (targetNames.isNotEmpty) return targetNames;
    return _listConfigNames(
      project,
      project.object(project.rootObjectId)?.string('buildConfigurationList'),
    );
  }

  static List<String> _listConfigNames(PbxProject project, String? listId) {
    final list = project.object(listId);
    if (list == null) return const [];
    return [
      for (final id in list.stringList('buildConfigurations'))
        if (project.object(id) case final config?
            when config.isa == 'XCBuildConfiguration')
          config.string('name') ?? id,
    ];
  }

  static String _preferredStoreConfig(
    Iterable<String> configNames, {
    String? schemeConfiguration,
  }) {
    if (schemeConfiguration != null &&
        configNames.contains(schemeConfiguration)) {
      return schemeConfiguration;
    }
    if (configNames.contains(_storeConfiguration)) return _storeConfiguration;
    for (final name in configNames) {
      if (name.startsWith('$_storeConfiguration-')) return name;
    }
    return _storeConfiguration;
  }

  static String _flavorOf(String configName) =>
      _flavoredConfigPattern.firstMatch(configName)?.group(1) ?? '';

  static bool _hasBuildVariable(String value) =>
      value.contains(r'$(') || value.contains(r'${');

  static String? _nonVariableString(Object? value) {
    final text = _string(value);
    if (text == null || _hasBuildVariable(text)) return null;
    return text;
  }

  static String _formatConfigValues(Map<String, String?> values) => [
    for (final MapEntry(:key, :value) in values.entries)
      '$key ${value ?? '(unset)'}',
  ].join(', ');

  static String? _string(Object? value) {
    if (value is! String) return null;
    final text = value.trim();
    return text.isEmpty ? null : text;
  }

  static String _slug(String text) => text
      .toLowerCase()
      .replaceAll(RegExp('[^a-z0-9]+'), '_')
      .replaceAll(RegExp(r'^_|_$'), '');
}
