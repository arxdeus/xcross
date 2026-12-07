// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/flutter/project/pbx_project_reader.dart';

/// Whether the fallback scan of [hostDirectory] (the iOS app directory) keeps
/// [path]: a `.swift` file under it outside [isExcludedSwiftHostSegment]
/// directories.
@internal
bool isSwiftHostSource(String path, {required String hostDirectory}) {
  if (p.extension(path) != '.swift') return false;
  if (!p.isWithin(hostDirectory, path)) return false;
  return !p
      .split(p.relative(path, from: hostDirectory))
      .any(isExcludedSwiftHostSegment);
}

/// Whether the fallback scan of [hostDirectory] finds any Swift source.
@internal
bool containsSwiftHostSource(
  HostFileSystemInterface files,
  String hostDirectory,
) => swiftHostSources(files, hostDirectory).isNotEmpty;

/// The [isSwiftHostSource] files under [hostDirectory], sorted, skipping
/// nested Swift packages (directories with their own `Package.swift`).
@internal
List<String> swiftHostSources(
  HostFileSystemInterface files,
  String hostDirectory,
) {
  final out = <String>[];
  final root = files.directory(hostDirectory);
  if (!root.existsSync()) return out;
  final pending = [root];
  while (pending.isNotEmpty) {
    final List<FileSystemEntity> entries;
    try {
      entries = pending.removeLast().listSync(followLinks: false);
    } on FileSystemException {
      continue;
    }
    for (final entry in entries) {
      if (entry is Directory) {
        if (!isExcludedSwiftHostSegment(p.basename(entry.path)) &&
            !files.file(p.join(entry.path, 'Package.swift')).existsSync()) {
          pending.add(entry);
        }
      } else if (entry is File &&
          isSwiftHostSource(entry.path, hostDirectory: hostDirectory)) {
        out.add(entry.path);
      }
    }
  }
  return out..sort();
}

/// Path segments whose Swift files are never part of the host xcross
/// compiles: hidden directories, build outputs, Xcode preview assets, unit
/// and UI test targets, and dependency checkouts.
@internal
bool isExcludedSwiftHostSegment(String segment) =>
    segment.startsWith('.') ||
    segment == 'build' ||
    segment == 'DerivedData' ||
    segment == 'SourcePackages' ||
    segment == 'checkouts' ||
    segment == 'Preview Content' ||
    segment == 'Pods' ||
    segment == 'Carthage' ||
    segment.endsWith('Tests');

/// The Swift sources of the SwiftUI host in [directory].
@internal
final class SwiftHostSources {
  const SwiftHostSources(
    this.directory, {
    required this.sources,
    required this.fromProject,
    this.warnings = const [],
  });

  /// The iOS app directory.
  final String directory;

  /// Absolute paths of the Swift files to compile, sorted.
  final List<String> sources;

  /// Whether [sources] come from the Xcode app target rather than a scan.
  final bool fromProject;

  /// Why the Xcode app target could not be used as is.
  final List<String> warnings;
}

/// The Swift sources of the iOS app in [iosAppDir]: those of the app target
/// of the Xcode project `IosAppConfigLoader` reads, when it lists any that
/// exist, otherwise the [swiftHostSources] scan.
@internal
SwiftHostSources resolveSwiftHostSources(
  HostFileSystemInterface files,
  String iosAppDir,
) {
  final warnings = <String>[];
  final reader = PbxProjectReader(files, p.context);
  final found = reader.findParsedPbxprojIn(iosAppDir);
  final path = found?.path;
  final project = found?.project;
  final target = project?.applicationTarget;
  if (path != null && project == null) {
    warnings.add(
      'Could not parse $path; scanning $iosAppDir for Swift sources instead.',
    );
  }
  if (project != null && target != null) {
    final listed = {
      ...project.buildPhaseFiles(target, 'PBXSourcesBuildPhase'),
      ...project.synchronizedFiles(target, fileSystem: files),
    }.where((f) => p.extension(f) == '.swift');
    final present = <String>[];
    final missing = <String>[];
    for (final f in listed) {
      (files.file(f).existsSync() ? present : missing).add(p.normalize(f));
    }
    if (missing.isNotEmpty) {
      warnings.add(
        'Swift sources of the iOS app target in $path are missing: '
        '${missing.join(', ')}.',
      );
    }
    if (present.isNotEmpty) {
      return SwiftHostSources(
        iosAppDir,
        sources: present..sort(),
        fromProject: true,
        warnings: warnings,
      );
    }
    warnings.add(
      'The iOS app target in $path lists no Swift sources; scanning '
      '$iosAppDir instead.',
    );
  }
  return SwiftHostSources(
    iosAppDir,
    sources: swiftHostSources(files, iosAppDir),
    fromProject: false,
    warnings: warnings,
  );
}
