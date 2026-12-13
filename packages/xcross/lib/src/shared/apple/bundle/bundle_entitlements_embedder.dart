// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:typed_data';

import 'package:apple_developer_kit/shared/appstoreconnect/asc_capabilities.dart';
import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/shared/signing/adhoc_signer.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';
import 'package:xcross/src/shared/apple/entitlements/entitlements_resolver.dart';
import 'package:xcross/src/shared/apple/mach_o.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/artifact/app_capabilities.dart';
import 'package:xcross/src/shared/artifact/app_entitlements.dart';
import 'package:xcross/src/shared/artifact/embedded_extension.dart';

/// Resolved entitlement dictionary, App Groups, and derived `Info.plist`
/// hand-off metadata for one Apple bundle target.
@internal
final class ResolvedBundleEntitlements {
  const ResolvedBundleEntitlements({
    required this.entitlements,
    required this.plistMetadata,
    required this.appGroups,
  });

  static const empty = ResolvedBundleEntitlements(
    entitlements: {},
    plistMetadata: {},
    appGroups: [],
  );

  final Map<String, Object?> entitlements;
  final Map<String, Object?> plistMetadata;
  final List<String> appGroups;
}

/// One executable inside a staged `.app` or `.appex` bundle to ad-hoc sign
/// with its declared entitlements.
@internal
@immutable
final class EntitledBundleTarget {
  const EntitledBundleTarget({
    required this.bundlePath,
    required this.executableName,
    required this.identifier,
    required this.entitlements,
  });

  final String bundlePath;
  final String executableName;
  final String identifier;
  final Map<String, Object?> entitlements;
}

/// Shared pure-Dart entitlement variable expansion, `Info.plist` metadata
/// synthesis, and ad-hoc Mach-O entitlement embedding across Flutter, Compose,
/// and Swift/Xcode bundles.
@internal
final class BundleEntitlementsEmbedder {
  const BundleEntitlementsEmbedder({
    required this.fileSystem,
    required this.paths,
    this.log,
    this.warn,
  });

  final HostFileSystemInterface fileSystem;
  final p.Context paths;
  final Log? log;
  final void Function(String message)? warn;

  void _warn(String message) {
    if (warn case final callback?) {
      callback(message);
    } else {
      log?.logWarn(message);
    }
  }

  /// Resolves entitlements using [EntitlementsResolver], expands build settings,
  /// drops unresolved team-scoped values (`$(AppIdentifierPrefix)`,
  /// `$(TeamIdentifierPrefix)`), and synthesizes hand-off metadata.
  ResolvedBundleEntitlements resolve({
    required String projectRoot,
    required String appName,
    PbxProject? project,
    PbxObject? pbxTarget,
    String configuration = 'Debug',
    SettingExpander? expand,
    String? explicitEntitlementsPath,
    String? declaredSetting,
    List<String> searchFirst = const [],
    bool allowSearchFallback = true,
    Map<String, String> variables = const {},
    bool includePlistMetadata = true,
    String subject = 'the app',
  }) {
    final resolver = EntitlementsResolver(
      fileSystem,
      paths: paths,
      warn: _warn,
    );

    Map<String, Object?>? rawEntitlements;
    if (explicitEntitlementsPath != null &&
        explicitEntitlementsPath.isNotEmpty) {
      rawEntitlements = resolver.read(
        explicitEntitlementsPath,
        subject: subject,
      );
    } else if (declaredSetting != null &&
        declaredSetting.trim().isNotEmpty &&
        project != null) {
      final path = resolver.declaredPath(
        project,
        declaredSetting.trim(),
        expand: expand ?? (value) => value,
        subject: subject,
      );
      if (path != null) {
        rawEntitlements = resolver.read(path, subject: subject);
      }
    } else if (allowSearchFallback) {
      rawEntitlements = resolver
          .resolve(
            project: project,
            target: pbxTarget,
            configuration: configuration,
            expand: expand,
            root: projectRoot,
            appName: appName,
            searchFirst: searchFirst,
            subject: subject,
          )
          ?.entitlements;
    }

    if (rawEntitlements == null || rawEntitlements.isEmpty) {
      return ResolvedBundleEntitlements.empty;
    }

    final expanded = <String, Object?>{};
    final dropped = <String>[];
    for (final entry in rawEntitlements.entries) {
      final value = expandEntitlementValue(entry.value, variables);
      if (value == null) {
        dropped.add(entry.key);
      } else {
        expanded[entry.key] = value;
      }
    }
    if (dropped.isNotEmpty) {
      log?.logTrace(
        'Omitting team-scoped entitlement values of $subject '
        '(require signing team): ${dropped.join(', ')}',
      );
    }
    if (expanded.isEmpty) return ResolvedBundleEntitlements.empty;

    final appGroups = extractAppGroups(expanded);
    if (!includePlistMetadata) {
      return ResolvedBundleEntitlements(
        entitlements: expanded,
        plistMetadata: const {},
        appGroups: appGroups,
      );
    }
    final capabilities = AscCapabilities.forEntitlements(expanded);
    final metadata = <String, Object?>{
      if (capabilities.isNotEmpty) AppCapabilities.infoPlistKey: capabilities,
      AppEntitlements.infoPlistKey: expanded,
      if (appGroups.isNotEmpty)
        AppExtensionEntitlements.appGroupsInfoKey: appGroups,
    };
    return ResolvedBundleEntitlements(
      entitlements: expanded,
      plistMetadata: metadata,
      appGroups: appGroups,
    );
  }

  /// Embeds [targets] bottom-up (or in caller order) by ad-hoc signing each
  /// executable with its declared entitlements and `Info.plist`.
  Future<List<String>> embedTargets(
    List<EntitledBundleTarget> targets, {
    bool skipNonMachO = false,
  }) async {
    final signed = <String>[];
    for (final target in targets) {
      final path = paths.join(target.bundlePath, target.executableName);
      final file = fileSystem.file(path);
      if (!file.existsSync()) continue;
      final bytes = await file.readAsBytes();
      if (skipNonMachO && !_isThinArm64MachO(bytes)) continue;
      try {
        final info = await fileSystem
            .file(paths.join(target.bundlePath, 'Info.plist'))
            .readAsBytes();
        final output = AdHocSigner.sign(
          bytes,
          path: path,
          identifier: target.identifier,
          entitlements: target.entitlements,
          infoPlist: info,
        );
        await file.writeAsBytes(output, flush: true);
        fileSystem.makeExecutable(path);
      } on AppleError catch (error) {
        _warn(
          'Could not embed entitlements in $path: ${error.message}. '
          'External re-signers may not see embedded entitlements.',
        );
        continue;
      }
      log?.logTrace(
        'embedded entitlements in ${paths.basename(target.bundlePath)}: '
        '${target.entitlements.keys.join(', ')}',
      );
      signed.add(path);
    }
    return signed;
  }

  /// Resolves [bundleEntitlements] (mapping bundle dir -> entitlements dict),
  /// signing nested `.appex` bundles before [appPath], and returns signed paths.
  Future<List<String>> embedMap(
    Map<String, Map<String, Object?>> bundleEntitlements, {
    required String appPath,
    bool skipNonMachO = true,
  }) {
    if (bundleEntitlements.isEmpty) return Future.value(const []);
    final entries = bundleEntitlements.entries.toList()
      ..sort((a, b) {
        final aIsApp = paths.equals(a.key, appPath) ? 1 : 0;
        final bIsApp = paths.equals(b.key, appPath) ? 1 : 0;
        if (aIsApp != bIsApp) return aIsApp.compareTo(bIsApp);
        return a.key.compareTo(b.key);
      });

    final targets = <EntitledBundleTarget>[];
    for (final entry in entries) {
      if (entry.value.isEmpty) continue;
      final bundleDir = entry.key;
      final plistFile = fileSystem.file(paths.join(bundleDir, 'Info.plist'));
      if (!plistFile.existsSync()) continue;
      final Object decoded;
      try {
        decoded = EntitlementsResolver.parsePlist(plistFile.readAsBytesSync());
      } on Object {
        continue;
      }
      if (decoded is! Map) continue;
      final execName = decoded['CFBundleExecutable'];
      final identifier = decoded['CFBundleIdentifier'];
      if (execName is! String ||
          execName.isEmpty ||
          identifier is! String ||
          identifier.isEmpty) {
        continue;
      }
      targets.add(
        EntitledBundleTarget(
          bundlePath: bundleDir,
          executableName: execName,
          identifier: identifier,
          entitlements: entry.value,
        ),
      );
    }
    return embedTargets(targets, skipNonMachO: skipNonMachO);
  }

  /// Extracts normalized `com.apple.security.application-groups` entries from
  /// an expanded entitlements dictionary.
  static List<String> extractAppGroups(Map<String, Object?> entitlements) {
    final rawGroups = entitlements['com.apple.security.application-groups'];
    return <String>[
      if (rawGroups is List)
        for (final group in rawGroups)
          if (group is String &&
              group.trim().isNotEmpty &&
              !group.contains(r'$'))
            group.trim(),
    ];
  }

  /// Expands `$(VAR)` / `${VAR}` placeholders in [value], returning null when
  /// unresolvable team-scoped placeholders remain.
  static Object? expandEntitlementValue(
    Object? value,
    Map<String, String> variables,
  ) {
    if (value is String) {
      final expanded = variables.isEmpty
          ? value
          : expandBuildSettings(value, variables, preserveUnknown: true);
      if (expanded.contains(r'$(') || expanded.contains(r'${')) {
        return null;
      }
      return expanded;
    }
    if (value is List) {
      final kept = <Object?>[
        for (final element in value)
          if (expandEntitlementValue(element, variables) case final Object item)
            item,
      ];
      return kept.isEmpty && value.isNotEmpty ? null : kept;
    }
    if (value is Map) {
      return <String, Object?>{
        for (final entry in value.entries)
          if (entry.key is String)
            if (expandEntitlementValue(entry.value, variables)
                case final Object item)
              entry.key as String: item,
      };
    }
    if (value is ByteData) return Uint8List.sublistView(value);
    return value;
  }

  static bool _isThinArm64MachO(Uint8List bytes) {
    if (bytes.length < MachOConstants.headerSize64) return false;
    final data = ByteData.sublistView(bytes);
    return data.getUint32(0, Endian.little) == MachOConstants.magic64 &&
        data.getUint32(4, Endian.little) == MachOConstants.cpuTypeArm64;
  }
}
