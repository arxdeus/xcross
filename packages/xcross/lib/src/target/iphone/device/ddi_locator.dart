// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';

/// A developer disk image and its signature.
@internal
typedef DeveloperDiskImagePaths = ({String image, String signature});

/// Finds a user-supplied developer disk image for an iOS version. Never
/// downloads anything.
///
/// Search order: [explicitDir] (`--ddi`), `XCROSS_DDI_DIR`, then
/// `<configRoot>/xcross/DeviceSupport`. Each root may hold the image directly
/// or in a version folder named like Xcode's `DeviceSupport` (`16.4`, `16`,
/// `16.4 (20E247)`); the closest version folder wins.
@internal
final class DdiLocator {
  DdiLocator({required this.host, Map<String, String>? environment})
    : _environment = environment ?? host.environment.values;

  final PlatformHostInterface host;
  final Map<String, String> _environment;

  static const imageName = 'DeveloperDiskImage.dmg';
  static final _versionPrefix = RegExp(r'^(\d+(?:\.\d+)*)(?:$| )');

  DeveloperDiskImagePaths? find(String osVersion, {String? explicitDir}) {
    final targetParts = _parseVersion(osVersion);
    if (targetParts == null) return null;
    final paths = host.paths.context;
    final explicit = explicitDir?.trim();
    final envDir = host.environment
        .lookup(_environment, 'XCROSS_DDI_DIR')
        ?.trim();
    final configRoot = host.paths.configRoot.trim();
    final roots = [
      if (explicit != null && explicit.isNotEmpty) explicit,
      if (envDir != null && envDir.isNotEmpty) envDir,
      if (configRoot.isNotEmpty)
        paths.join(configRoot, 'xcross', 'DeviceSupport'),
    ];
    for (final root in roots) {
      for (final directory in [
        root,
        ..._versionFolders(root, osVersion.trim(), targetParts),
      ]) {
        final image = paths.join(directory, imageName);
        final signature = '$image.signature';
        if (host.fileSystem.file(image).existsSync() &&
            host.fileSystem.file(signature).existsSync()) {
          return (image: image, signature: signature);
        }
      }
    }
    return null;
  }

  /// Version folders under [root], best match first: exact version, then
  /// exact version with build suffix, then same `major.minor` (exact, then
  /// build suffix, then patch variants), then other `major.*` sorted
  /// numerically descending (`16.10` > `16.9`), then bare `major`.
  List<String> _versionFolders(
    String root,
    String osVersion,
    List<int> targetParts,
  ) {
    final directory = host.fileSystem.directory(root);
    final List<FileSystemEntity> entries;
    try {
      if (!directory.existsSync()) return const [];
      entries = directory.listSync(followLinks: false);
    } on FileSystemException {
      return const [];
    }
    final paths = host.paths.context;
    final major = targetParts[0];
    final minor = targetParts.length > 1 ? targetParts[1] : null;
    final minorLabel = minor == null ? null : '$major.$minor';

    final candidates = <({String name, List<int> version, int rank})>[];
    for (final entity in entries) {
      if (entity is! Directory && entity is! Link) continue;
      // Separator-agnostic: listings can come back in host-native form.
      final name = entity.path
          .split(RegExp(r'[\\/]'))
          .lastWhere((s) => s.isNotEmpty);
      if (entity is Link) {
        try {
          if (!host.fileSystem.directory(paths.join(root, name)).existsSync()) {
            continue;
          }
        } on FileSystemException {
          continue;
        }
      }
      final version = _parseLeadingVersion(name);
      if (version == null || version.first != major) continue;
      final rank = _rank(
        name: name,
        version: version,
        osVersion: osVersion,
        minor: minor,
        minorLabel: minorLabel,
      );
      candidates.add((name: name, version: version, rank: rank));
    }

    candidates.sort((a, b) {
      final byRank = a.rank.compareTo(b.rank);
      if (byRank != 0) return byRank;
      final byVersion = _compareVersionsDesc(a.version, b.version);
      if (byVersion != 0) return byVersion;
      return b.name.compareTo(a.name);
    });
    return [
      for (final candidate in candidates) paths.join(root, candidate.name),
    ];
  }

  static int _rank({
    required String name,
    required List<int> version,
    required String osVersion,
    required int? minor,
    required String? minorLabel,
  }) {
    if (name == osVersion) return 0;
    if (name.startsWith('$osVersion ')) return 1;
    if (minor != null && version.length >= 2 && version[1] == minor) {
      if (name == minorLabel) return 2;
      if (name.startsWith('$minorLabel ')) return 3;
      return 4;
    }
    if (version.length >= 2) return 5;
    return 6;
  }

  static List<int>? _parseVersion(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final parts = <int>[];
    for (final segment in trimmed.split('.')) {
      final value = int.tryParse(segment);
      if (value == null || value < 0) return null;
      parts.add(value);
    }
    return parts.isEmpty ? null : parts;
  }

  static List<int>? _parseLeadingVersion(String name) {
    final match = _versionPrefix.firstMatch(name);
    if (match == null) return null;
    return _parseVersion(match.group(1)!);
  }

  static int _compareVersionsDesc(List<int> a, List<int> b) {
    final length = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < length; i++) {
      final left = i < a.length ? a[i] : 0;
      final right = i < b.length ? b[i] : 0;
      final cmp = right.compareTo(left);
      if (cmp != 0) return cmp;
    }
    return b.length.compareTo(a.length);
  }
}
