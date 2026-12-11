// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

// Reads and reports the iOS settings of a Flutter project.
import 'dart:convert';
import 'dart:typed_data';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/apple/entitlements/entitlements_resolver.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project_reader.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/models/pubspec_info.dart';
import 'package:xcross/src/shared/flutter/project/pubspec_info_reader.dart';
import 'package:xcross/src/shared/inspect/plist_reader.dart';

/// How a value stands.
@internal
enum InspectStatus { ok, info, warning, error }

/// One row of the report.
@internal
@immutable
final class InspectItem {
  const InspectItem({
    required this.id,
    required this.label,
    required this.value,
    this.status = InspectStatus.ok,
    this.message,
    this.path,
    this.secret = false,
    this.code,
  });

  /// Stable within its group (`bundle_id`, `firebase_app_id`, …).
  final String id;
  final String label;
  final String? value;
  final InspectStatus status;

  /// Why it is not `ok`, in plain words (or a note for `ok`).
  final String? message;

  /// The project-relative file the value was read from.
  final String? path;

  /// An API key or token: masked in both text and JSON output.
  final bool secret;

  /// A stable problem code (`bundle_id.configs_differ`, …) the desktop app
  /// can attach a fix to.
  final String? code;

  /// Display-safe value with secrets redacted regardless of length.
  String? get displayValue {
    final raw = value;
    if (raw == null) return null;
    return secret ? maskSecret(raw) : raw;
  }

  /// Redacts [value] regardless of length. Short secrets (< 12 characters) are
  /// replaced completely; longer secrets keep at most 3 leading and 3 trailing
  /// characters so at least half of the secret is always hidden.
  static String maskSecret(String value) {
    if (value.length < 12) return '••••';
    return '${value.substring(0, 3)}…${value.substring(value.length - 3)}';
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'value': displayValue,
    'status': status.name,
    if (message != null) 'message': message,
    if (path != null) 'path': path,
    if (secret) 'secret': true,
    if (code != null) 'code': code,
  };
}

@internal
@immutable
final class InspectGroup {
  const InspectGroup(this.id, this.title, this.items);
  final String id;
  final String title;
  final List<InspectItem> items;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'items': [for (final item in items) item.toJson()],
  };
}

/// The whole report.
@internal
@immutable
final class ProjectInspection {
  const ProjectInspection({
    required this.projectRoot,
    required this.bundleId,
    required this.teamId,
    required this.version,
    required this.build,
    required this.groups,
  });

  final String projectRoot;

  /// The app target's bundle ID for store builds (Release).
  final String? bundleId;
  final String? teamId;
  final String? version;
  final int? build;
  final List<InspectGroup> groups;

  Iterable<InspectItem> get items => groups.expand((g) => g.items);

  int count(InspectStatus status) =>
      items.where((i) => i.status == status).length;

  Map<String, Object?> toJson() => {
    'v': 1,
    'type': 'project_inspect',
    'project': projectRoot,
    'bundleId': bundleId,
    'teamId': teamId,
    'version': version,
    'build': build,
    'errors': count(InspectStatus.error),
    'warnings': count(InspectStatus.warning),
    'groups': [for (final group in groups) group.toJson()],
  };
}

/// Reads a Flutter project's iOS setup. Never writes.
@internal
final class ProjectInspector {
  ProjectInspector({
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
  static final _flavoredConfigPattern = RegExp(
    r'^(?:Debug|Profile|Release)-(.+)$',
    caseSensitive: false,
  );

  static void _ignoreLog(String _) {}

  String _rel(String path) =>
      paths.relative(path, from: projectRoot).replaceAll(r'\', '/');

  String? _read(List<String> parts) {
    final path = paths.joinAll([projectRoot, ...parts]);
    final file = fileSystem.file(path);
    if (!file.existsSync()) return null;
    try {
      return file.readAsStringSync();
    } on Object catch (error) {
      _logVerbose('Could not read ${_rel(path)}: $error');
      return null;
    }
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

  PubspecInfo? _readPubspec() {
    try {
      return PubspecInfoReader(fileSystem, paths).loadSync(projectRoot);
    } on FlutterBuildError catch (error) {
      _logVerbose('Could not read pubspec.yaml: ${error.message}');
      return null;
    } on Object catch (error) {
      _logVerbose('Could not read pubspec.yaml: $error');
      return null;
    }
  }

  ProjectInspection inspect() {
    final iosDir = paths.join(projectRoot, 'ios');
    final foundPbx = pbxReader.findParsedPbxprojIn(iosDir);
    final pbxPath = foundPbx?.path;
    final project = foundPbx?.project;
    final app = project?.applicationTarget;
    final pbxRel = pbxPath == null ? null : _rel(pbxPath);

    final pubspecInfo = _readPubspec();
    final version = _parsePubspecVersion(pubspecInfo);

    final appGroup = <InspectItem>[];
    String? bundleId;
    String? teamId;
    var storeConfig = _storeConfiguration;
    var storeSettings = const <String, Object?>{};
    var buildVariables = const <String, String>{};

    if (project != null && app != null) {
      final configNames = _configurationNames(project, app);
      storeConfig = _preferredStoreConfig(configNames);
      storeSettings = project.buildSettings(
        app,
        preferredConfiguration: storeConfig,
      );
      buildVariables = _buildSettingVariables(
        project: project,
        target: app,
        settings: storeSettings,
        configuration: storeConfig,
      );
    }

    final infoPath = _resolveInfoPlistPath(
      project: project,
      storeSettings: storeSettings,
      buildVariables: buildVariables,
    );
    final infoRel = _rel(infoPath);
    final infoResult = _readPlistFile(infoPath);
    final info = infoResult.values;
    final infoCorrupt = infoResult.exists && info == null;

    if (project == null || app == null) {
      appGroup.add(_missingIosAppItem(pbxRel));
    } else {
      final effectiveConfigs = _effectiveConfigurations(project, app);

      final bundleResult = _inspectBundleId(
        effectiveConfigs: effectiveConfigs,
        storeConfig: storeConfig,
        pbxRel: pbxRel,
      );
      bundleId = bundleResult.bundleId;
      appGroup.add(bundleResult.item);

      if (bundleId != null) {
        appGroup.addAll(
          _inspectOtherTargets(
            project: project,
            app: app,
            bundleId: bundleId,
            storeConfig: storeConfig,
            pbxRel: pbxRel,
          ),
        );
      }

      final infoBundleItem = _inspectInfoBundleId(
        info: info,
        infoRel: infoRel,
        bundleId: bundleId,
      );
      if (infoBundleItem != null) appGroup.add(infoBundleItem);

      final signingResult = _inspectSigning(
        effectiveConfigs: effectiveConfigs,
        storeConfig: storeConfig,
        storeSettings: storeSettings,
        pbxRel: pbxRel,
      );
      teamId = signingResult.teamId;
      appGroup.addAll(signingResult.items);

      appGroup.add(
        _inspectDeploymentTarget(storeSettings: storeSettings, pbxRel: pbxRel),
      );
    }

    if (infoCorrupt) {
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

    appGroup.add(_inspectVersion(version: version, info: info));

    final pushResult = _inspectPush(
      project: project,
      app: app,
      storeConfig: storeConfig,
      buildVariables: buildVariables,
      pbxRel: pbxRel,
      info: info,
      infoRel: infoRel,
      pubspecInfo: pubspecInfo,
    );
    if (pushResult.corruptEntitlementsItem case final corruptItem?) {
      appGroup.add(corruptItem);
    }

    final groups = [
      InspectGroup('app', 'App', appGroup),
      ?pushResult.group,
      ?_firebase(bundleId),
      ?_otherKeys(info, infoRel),
    ];
    return ProjectInspection(
      projectRoot: projectRoot,
      bundleId: bundleId,
      teamId: teamId,
      version: version?.name,
      build: version?.build,
      groups: groups,
    );
  }

  // ------------------------------------------------------------------- app

  InspectItem _missingIosAppItem(String? pbxRel) {
    final message = pbxRel == null
        ? 'No ios/*.xcodeproj here. Run `flutter create --platforms ios .` '
              'in the project folder.'
        : '$pbxRel has no app target or could not be read.';
    return InspectItem(
      id: 'ios_project',
      label: 'iOS project',
      value: null,
      status: InspectStatus.error,
      code: 'project.no_ios_app',
      message: message,
    );
  }

  ({String? bundleId, InspectItem item}) _inspectBundleId({
    required Map<String, Map<String, Object?>> effectiveConfigs,
    required String storeConfig,
    required String? pbxRel,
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
    required PbxProject project,
    required PbxObject app,
    required String bundleId,
    required String storeConfig,
    required String? pbxRel,
  }) {
    final items = <InspectItem>[];
    final appUsesVariable = _hasBuildVariable(bundleId);

    for (final target in project.nativeTargets) {
      if (target.id == app.id) continue;
      final name = target.string('name') ?? target.id;
      final id = _string(
        project.buildSettings(
          target,
          preferredConfiguration: storeConfig,
        )['PRODUCT_BUNDLE_IDENTIFIER'],
      );
      if (id == null) continue;

      final isExtension = _isAppExtension(target);
      final isTest = _isTestTarget(target);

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
  }) {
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
    required Map<String, Map<String, Object?>> effectiveConfigs,
    required String storeConfig,
    required Map<String, Object?> storeSettings,
    required String? pbxRel,
  }) {
    final teams = {
      for (final MapEntry(:key, :value) in effectiveConfigs.entries)
        key: _string(value['DEVELOPMENT_TEAM']),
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

    final style = _string(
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
    required Map<String, Object?> storeSettings,
    required String? pbxRel,
  }) {
    final target = _string(storeSettings['IPHONEOS_DEPLOYMENT_TARGET']);
    final podfile = _podPlatform();
    final isVariable = target != null && _hasBuildVariable(target);
    final podHigher =
        target != null &&
        !isVariable &&
        podfile != null &&
        _compare(podfile, target) > 0;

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
    } else if (podHigher) {
      status = InspectStatus.error;
      code = 'deployment_target.podfile_higher';
      message =
          "The Podfile asks for iOS $podfile, higher than the app's "
          '$target: pods would not build. Set both to $podfile.';
    } else {
      status = InspectStatus.ok;
      code = null;
      message = podfile == null ? null : 'Podfile: $podfile';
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

  InspectItem _inspectVersion({
    required ({String name, int? build, String? buildLabel})? version,
    required Map<String, Object?>? info,
  }) {
    final shortVersion = _string(info?['CFBundleShortVersionString']);
    final bundleVersion = _string(info?['CFBundleVersion']);
    final hardCoded = [
      if (shortVersion != null && !_hasBuildVariable(shortVersion))
        'CFBundleShortVersionString = $shortVersion',
      if (bundleVersion != null && !_hasBuildVariable(bundleVersion))
        'CFBundleVersion = $bundleVersion',
    ];

    final InspectStatus status;
    final String? code;
    final String? message;

    if (version == null) {
      status = InspectStatus.warning;
      code = null;
      message = 'pubspec.yaml has no version: line.';
    } else if (hardCoded.isNotEmpty) {
      status = InspectStatus.warning;
      code = 'version.info_plist_fixed';
      message =
          'Info.plist hard-codes ${hardCoded.join(' and ')}, so the pubspec '
          r'version is ignored. Use $(FLUTTER_BUILD_NAME) and '
          r'$(FLUTTER_BUILD_NUMBER).';
    } else {
      status = InspectStatus.ok;
      code = null;
      message = null;
    }

    return InspectItem(
      id: 'version',
      label: 'Version',
      value: version == null
          ? null
          : '${version.name} (${version.buildLabel ?? '1'})',
      path: 'pubspec.yaml',
      status: status,
      code: code,
      message: message,
    );
  }

  static ({String name, int? build, String? buildLabel})? _parsePubspecVersion(
    PubspecInfo? pubspecInfo,
  ) {
    final raw = pubspecInfo?.version;
    if (raw == null || raw.isEmpty) return null;
    final match = RegExp(
      r'^([0-9]+(?:\.[0-9]+){1,2}(?:-[0-9A-Za-z.-]+)?)(?:\+([0-9A-Za-z.-]+))?$',
    ).firstMatch(raw);
    if (match == null) return null;
    final buildMetadata = match.group(2);
    return (
      name: match.group(1)!,
      build: buildMetadata == null ? null : int.tryParse(buildMetadata),
      buildLabel: buildMetadata,
    );
  }

  // ------------------------------------------------------------------ push

  ({InspectGroup? group, InspectItem? corruptEntitlementsItem}) _inspectPush({
    required PbxProject? project,
    required PbxObject? app,
    required String storeConfig,
    required Map<String, String> buildVariables,
    required String? pbxRel,
    required Map<String, Object?>? info,
    required String infoRel,
    required PubspecInfo? pubspecInfo,
  }) {
    final resolver = EntitlementsResolver(
      fileSystem,
      paths: paths,
      warn: _logVerbose,
    );
    final declaredSetting = project == null || app == null
        ? null
        : resolver.declaredSetting(project, app, configuration: storeConfig);

    final String? entitlementsPath;
    var unresolvedEntitlementsSetting = false;
    if (declaredSetting != null) {
      entitlementsPath = resolver.declaredPath(
        project!,
        declaredSetting,
        expand: (value) => _expandBuildSetting(value, buildVariables),
        subject: app!.string('name') ?? 'the app',
      );
      unresolvedEntitlementsSetting = entitlementsPath == null;
    } else {
      entitlementsPath = paths.join(
        projectRoot,
        'ios',
        'Runner',
        'Runner.entitlements',
      );
    }

    final entitlementsResult = entitlementsPath == null
        ? null
        : _readPlistFile(entitlementsPath);
    final entitlementsExists = entitlementsResult?.exists ?? false;
    final declared = entitlementsResult?.values;
    final entitlementsCorrupt = entitlementsExists && declared == null;
    final entitlementsRel = entitlementsExists ? _rel(entitlementsPath!) : null;

    final aps = _string(declared?['aps-environment']);
    final modes = info?['UIBackgroundModes'];
    final remote = modes is List && modes.contains('remote-notification');
    final messaging =
        pubspecInfo?.dependencies.contains('firebase_messaging') ?? false;

    if (aps == null && !remote && !messaging) {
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
        path: pbxRel,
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

    final shouldWarnNotLinked = declaredSetting == null && entitlementsExists;
    final backgroundMessage = remote
        ? null
        : 'UIBackgroundModes has no remote-notification: silent pushes do '
              'not wake the app (visible notifications still arrive).';

    return (
      group: InspectGroup('push', 'Push notifications', [
        apsItem,
        if (shouldWarnNotLinked)
          InspectItem(
            id: 'entitlements_linked',
            label: 'Entitlements file',
            value: entitlementsRel,
            path: entitlementsRel,
            status: InspectStatus.warning,
            code: 'push.entitlements_not_linked',
            message:
                'Not linked in the Xcode project (no CODE_SIGN_ENTITLEMENTS '
                'in $storeConfig); neither Xcode nor xcross will embed it.',
          ),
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

  // -------------------------------------------------------------- firebase

  InspectGroup? _firebase(String? bundleId) {
    const plistPath = 'ios/Runner/GoogleService-Info.plist';
    const optionsPath = 'lib/firebase_options.dart';
    const jsonPath = 'firebase.json';

    final plistResult = _readPlistFile(
      paths.join(projectRoot, 'ios', 'Runner', 'GoogleService-Info.plist'),
    );
    final plist = plistResult.values;
    final plistCorrupt = plistResult.exists && plist == null;

    final options = _read(['lib', 'firebase_options.dart']);
    final firebaseJson = _read(['firebase.json']);
    final iosOptions = options == null ? null : firebaseIosOptions(options);
    final jsonIds = firebaseJson == null
        ? const <String>{}
        : firebaseJsonIosAppIds(firebaseJson, logVerbose: _logVerbose);

    if (!plistResult.exists && iosOptions == null && jsonIds.isEmpty) {
      return null;
    }

    final items = <InspectItem>[];
    final plistBundle = _string(plist?['BUNDLE_ID']);
    final plistApp = _string(plist?['GOOGLE_APP_ID']);
    final plistProject = _string(plist?['PROJECT_ID']);
    final optionsBundle = _string(iosOptions?['iosBundleId']);
    final optionsApp = _string(iosOptions?['appId']);
    final optionsProject = _string(iosOptions?['projectId']);

    if (plistCorrupt) {
      items.add(
        const InspectItem(
          id: 'plist',
          label: 'GoogleService-Info.plist',
          value: null,
          path: plistPath,
          status: InspectStatus.error,
          code: 'firebase.plist_unreadable',
          message: '$plistPath exists but could not be parsed as a plist.',
        ),
      );
    } else if (!plistResult.exists) {
      items.add(
        const InspectItem(
          id: 'plist',
          label: 'GoogleService-Info.plist',
          value: null,
          path: plistPath,
          status: InspectStatus.error,
          code: 'firebase.no_plist',
          message:
              'Missing: native Firebase on iPhone needs it. Download it for '
              'this bundle ID from the Firebase console and import it.',
        ),
      );
    }

    // The bundle ID each file is for.
    for (final (id, label, value, path) in [
      ('plist_bundle_id', 'Plist bundle ID', plistBundle, plistPath),
      (
        'options_bundle_id',
        'firebase_options.dart bundle ID',
        optionsBundle,
        optionsPath,
      ),
    ]) {
      if (value == null) continue;
      final ok =
          bundleId == null || _hasBuildVariable(bundleId) || value == bundleId;
      items.add(
        InspectItem(
          id: id,
          label: label,
          value: value,
          path: path,
          status: ok ? InspectStatus.ok : InspectStatus.error,
          code: ok ? null : 'firebase.bundle_mismatch',
          message: ok
              ? null
              : 'Firebase is set up for $value, the app is $bundleId: '
                    'Firebase rejects the app. Import the plist for $bundleId.',
        ),
      );
    }

    // The Firebase iOS app across GoogleService-Info.plist,
    // firebase_options.dart, and firebase.json.
    final firebaseAppItem = _inspectFirebaseAppId(
      plistApp: plistApp,
      optionsApp: optionsApp,
      jsonIds: jsonIds,
      plistPath: plistPath,
      optionsPath: optionsPath,
      jsonPath: jsonPath,
    );
    if (firebaseAppItem != null) items.add(firebaseAppItem);

    final projectValue = plistProject ?? optionsProject;
    if (projectValue != null) {
      final projects = <String>{?plistProject, ?optionsProject};
      final projectsDiffer = projects.length > 1;
      items.add(
        InspectItem(
          id: 'firebase_project',
          label: 'Firebase project',
          value: projectValue,
          path: plistProject != null ? plistPath : optionsPath,
          status: projectsDiffer ? InspectStatus.error : InspectStatus.ok,
          code: projectsDiffer ? 'firebase.project_mismatch' : null,
          message: projectsDiffer
              ? 'The plist and firebase_options.dart name different projects: '
                    '${projects.join(', ')}.'
              : null,
        ),
      );
    }

    final plistSender = _string(plist?['GCM_SENDER_ID']);
    final optionsSender = _string(iosOptions?['messagingSenderId']);
    if (plistSender ?? optionsSender case final sender?) {
      items.add(
        InspectItem(
          id: 'sender_id',
          label: 'Sender ID',
          value: sender,
          path: plistSender != null ? plistPath : optionsPath,
          status: InspectStatus.info,
        ),
      );
    }

    final plistKey = _string(plist?['API_KEY']);
    final optionsKey = _string(iosOptions?['apiKey']);
    if (plistKey ?? optionsKey case final key?) {
      final differ =
          plistKey != null && optionsKey != null && plistKey != optionsKey;
      items.add(
        InspectItem(
          id: 'firebase_api_key',
          label: 'iOS API key',
          value: key,
          path: plistKey != null ? plistPath : optionsPath,
          secret: true,
          status: differ ? InspectStatus.warning : InspectStatus.info,
          code: differ ? 'firebase.api_key_mismatch' : null,
          message: differ
              ? 'The plist and firebase_options.dart have different keys.'
              : null,
        ),
      );
    }

    final plistBucket = _string(plist?['STORAGE_BUCKET']);
    final optionsBucket = _string(iosOptions?['storageBucket']);
    if (plistBucket ?? optionsBucket case final bucket?) {
      items.add(
        InspectItem(
          id: 'storage_bucket',
          label: 'Storage bucket',
          value: bucket,
          path: plistBucket != null ? plistPath : optionsPath,
          status: InspectStatus.info,
        ),
      );
    }

    return InspectGroup('firebase', 'Firebase (iOS app)', items);
  }

  InspectItem? _inspectFirebaseAppId({
    required String? plistApp,
    required String? optionsApp,
    required Set<String> jsonIds,
    required String plistPath,
    required String optionsPath,
    required String jsonPath,
  }) {
    final value = plistApp ?? optionsApp ?? jsonIds.firstOrNull;
    if (value == null) return null;

    final String path;
    if (plistApp != null) {
      path = plistPath;
    } else if (optionsApp != null) {
      path = optionsPath;
    } else {
      path = jsonPath;
    }

    final plistDiffersFromOptions =
        plistApp != null && optionsApp != null && plistApp != optionsApp;
    final plistMissingFromJson =
        plistApp != null && jsonIds.isNotEmpty && !jsonIds.contains(plistApp);
    final optionsMissingFromJson =
        optionsApp != null &&
        jsonIds.isNotEmpty &&
        !jsonIds.contains(optionsApp);
    final hasMismatch =
        plistDiffersFromOptions ||
        plistMissingFromJson ||
        optionsMissingFromJson;

    final agreeingSources = [
      if (plistApp != null) plistPath,
      if (optionsApp != null) optionsPath,
      if (jsonIds.isNotEmpty) jsonPath,
    ];

    final String? message;
    if (hasMismatch) {
      final descriptions = [
        if (plistApp != null) '$plistPath $plistApp',
        if (optionsApp != null) '$optionsPath $optionsApp',
        if (jsonIds.isNotEmpty) '$jsonPath ${jsonIds.join(' / ')}',
      ];
      message =
          'The files name different Firebase apps: '
          '${descriptions.join(', ')}.';
    } else if (agreeingSources.length > 1) {
      message = '${agreeingSources.join(', ')} agree.';
    } else {
      message = null;
    }

    return InspectItem(
      id: 'firebase_app_id',
      label: 'Firebase iOS app',
      value: value,
      path: path,
      status: hasMismatch ? InspectStatus.error : InspectStatus.ok,
      code: hasMismatch ? 'firebase.app_mismatch' : null,
      message: message,
    );
  }

  // ------------------------------------------------------------ other keys

  static final _keyName = RegExp(
    r'(api_?key|app_?id|client_?id|client_?token|secret)$',
    caseSensitive: false,
  );

  InspectGroup? _otherKeys(Map<String, Object?>? info, String infoRel) {
    final items = <InspectItem>[];
    final delegate = _read(['ios', 'Runner', 'AppDelegate.swift']);
    final maps = delegate == null
        ? null
        : RegExp(
            r'''GMSServices\.provideAPIKey\(\s*"([^"]+)"''',
          ).firstMatch(delegate)?.group(1);
    if (maps != null) {
      items.add(
        InspectItem(
          id: 'google_maps_key',
          label: 'Google Maps key',
          value: maps,
          path: 'ios/Runner/AppDelegate.swift',
          secret: true,
          status: InspectStatus.info,
          message:
              'If the key is limited to iOS apps, it must allow this bundle ID '
              '(Google Cloud > Credentials).',
        ),
      );
    }
    for (final MapEntry(:key, :value) in (info ?? const {}).entries) {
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

  String _resolveInfoPlistPath({
    required PbxProject? project,
    required Map<String, Object?> storeSettings,
    required Map<String, String> buildVariables,
  }) {
    final fallback = paths.join(projectRoot, 'ios', 'Runner', 'Info.plist');
    if (project == null) return fallback;
    final configured = _string(storeSettings['INFOPLIST_FILE']);
    if (configured == null) return fallback;
    final expanded = _expandBuildSetting(configured, buildVariables);
    if (_hasBuildVariable(expanded)) {
      _logVerbose(
        'INFOPLIST_FILE "$configured" has an unresolved build variable; '
        'falling back to ios/Runner/Info.plist.',
      );
      return fallback;
    }
    return paths.isAbsolute(expanded)
        ? paths.normalize(expanded)
        : paths.normalize(paths.join(project.projectDirectory, expanded));
  }

  String _expandBuildSetting(String value, Map<String, String> variables) {
    try {
      return expandBuildSettings(value, variables, preserveUnknown: true);
    } on FormatException catch (error) {
      _logVerbose('Could not expand build setting "$value": $error');
      return value;
    }
  }

  static Map<String, String> _buildSettingVariables({
    required PbxProject project,
    required PbxObject target,
    required Map<String, Object?> settings,
    required String configuration,
  }) => {
    for (final entry in settings.entries)
      if (entry.value case final String value) entry.key: value,
    'TARGET_NAME': ?target.string('name'),
    'CONFIGURATION': configuration,
    'PROJECT_DIR': project.projectDirectory,
    'SOURCE_ROOT': project.projectDirectory,
    'SRCROOT': project.projectDirectory,
  };

  /// Configuration names declared on [target], or on the root project if
  /// [target] declares none.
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

  /// Effective (project + target layered) build settings per configuration.
  static Map<String, Map<String, Object?>> _effectiveConfigurations(
    PbxProject project,
    PbxObject target,
  ) {
    final names = _configurationNames(project, target);
    return {
      for (final name in names)
        name: project.buildSettings(target, preferredConfiguration: name),
    };
  }

  static String _preferredStoreConfig(Iterable<String> configNames) {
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

  static bool _isAppExtension(PbxObject target) {
    final type = target.string('productType') ?? '';
    return type == 'com.apple.product-type.app-extension' ||
        type.startsWith('com.apple.product-type.app-extension.') ||
        type == 'com.apple.product-type.tv-app-extension' ||
        type == 'com.apple.product-type.watchkit2-extension';
  }

  static bool _isTestTarget(PbxObject target) {
    final type = target.string('productType') ?? '';
    return type.contains('bundle.unit-test') || type.contains('ui-testing');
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

  String? _podPlatform() {
    final podfile = _read(['ios', 'Podfile']);
    if (podfile == null) return null;
    for (final line in const LineSplitter().convert(podfile)) {
      final match = RegExp(
        r'''^\s*platform\s+:ios\s*,\s*['"]([\d.]+)['"]''',
      ).firstMatch(line);
      if (match != null) return match.group(1);
    }
    return null;
  }

  /// Compares dotted version numbers.
  static int _compare(String a, String b) {
    final x = a.split('.').map((s) => int.tryParse(s) ?? 0).toList();
    final y = b.split('.').map((s) => int.tryParse(s) ?? 0).toList();
    for (var i = 0; i < 3; i++) {
      final d = (i < x.length ? x[i] : 0).compareTo(i < y.length ? y[i] : 0);
      if (d != 0) return d;
    }
    return 0;
  }
}

/// The fields of the `ios` options in a FlutterFire `firebase_options.dart`
/// (`appId`, `iosBundleId`, `projectId`, `apiKey`, …), or null when it has
/// none.
@internal
Map<String, String>? firebaseIosOptions(String source) {
  final block = firebaseIosBlock(source);
  if (block == null) return null;
  return {
    for (final m in RegExp(
      r'''(\w+)\s*:\s*['"]([^'"]*)['"]''',
    ).allMatches(source.substring(block.start, block.end)))
      m.group(1)!: m.group(2)!,
  };
}

/// Where the `static const FirebaseOptions ios = FirebaseOptions(...)` block
/// is in [source].
@internal
({int start, int end})? firebaseIosBlock(String source) {
  final start = RegExp(
    r'FirebaseOptions\s+ios\s*=\s*FirebaseOptions\s*\(',
  ).firstMatch(source);
  if (start == null) return null;
  var depth = 1;
  var i = start.end;
  while (i < source.length) {
    final c = source[i];
    if (c == '/' && i + 1 < source.length && source[i + 1] == '/') {
      i += 2;
      while (i < source.length && source[i] != '\n') {
        i++;
      }
      continue;
    }
    if (c == '/' && i + 1 < source.length && source[i + 1] == '*') {
      i += 2;
      var commentDepth = 1;
      while (i < source.length && commentDepth > 0) {
        if (source[i] == '/' && i + 1 < source.length && source[i + 1] == '*') {
          commentDepth++;
          i += 2;
        } else if (source[i] == '*' &&
            i + 1 < source.length &&
            source[i + 1] == '/') {
          commentDepth--;
          i += 2;
        } else {
          i++;
        }
      }
      continue;
    }
    final isRaw =
        c == 'r' &&
        i + 1 < source.length &&
        (source[i + 1] == "'" || source[i + 1] == '"');
    if (isRaw || c == "'" || c == '"') {
      if (isRaw) i++;
      final quote = source[i];
      final triple =
          i + 2 < source.length &&
          source[i + 1] == quote &&
          source[i + 2] == quote;
      i += triple ? 3 : 1;
      while (i < source.length) {
        if (!isRaw && source[i] == r'\') {
          i += 2;
          continue;
        }
        if (triple) {
          if (source[i] == quote &&
              i + 2 < source.length &&
              source[i + 1] == quote &&
              source[i + 2] == quote) {
            i += 3;
            break;
          }
        } else if (source[i] == quote) {
          i++;
          break;
        }
        i++;
      }
      continue;
    }
    if (c == '(') depth++;
    if (c == ')' && --depth == 0) return (start: start.end, end: i);
    i++;
  }
  return null;
}

/// The iOS Firebase app IDs a FlutterFire `firebase.json` names.
@internal
Set<String> firebaseJsonIosAppIds(
  String source, {
  void Function(String message)? logVerbose,
}) {
  final ids = <String>{};
  void walk(Object? node, {required bool ios}) {
    if (node is Map) {
      for (final MapEntry(:key, :value) in node.entries) {
        final inIos = ios || key == 'ios';
        if (inIos && value is String && value.contains(':ios:')) {
          ids.add(value);
        } else {
          walk(value, ios: inIos);
        }
      }
    } else if (node is List) {
      for (final value in node) {
        walk(value, ios: ios);
      }
    }
  }

  try {
    walk(jsonDecode(source), ios: false);
  } on FormatException catch (error) {
    logVerbose?.call('Could not parse firebase.json: $error');
  }
  return ids;
}
