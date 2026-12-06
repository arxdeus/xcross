import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/flutter/build/pbxproj.dart';

/// Whether [path] is a Swift source of the SwiftUI host in [hostDirectory]
/// (the iOS app directory, `<root>/iosApp` or a nested `<root>/<dir>/iosApp`)
/// that discovery reads.
///
/// Discovery and `compose run --watch` must agree on this set: a `.swift`
/// file discovery ignores (Xcode previews, test targets, CocoaPods or
/// Carthage checkouts) cannot change the build, so watching it would only
/// trigger a Kotlin/Native rebuild that produces the same app.
@internal
bool isSwiftHostSource(String path, {required String hostDirectory}) {
  if (p.extension(path) != '.swift') return false;
  if (!p.isWithin(hostDirectory, path)) return false;
  return !p
      .split(p.relative(path, from: hostDirectory))
      .any(isExcludedSwiftHostSegment);
}

/// Whether [hostDirectory] holds at least one [swiftHostSources] file.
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

/// The Swift sources of the iOS app in [iosAppDir]: its Xcode app target's
/// when it lists any that exist, otherwise the [swiftHostSources] scan.
@internal
({List<String> sources, bool fromProject, List<String> warnings})
resolveSwiftHostSources(HostFileSystemInterface files, String iosAppDir) {
  final warnings = <String>[];
  final candidates = _pbxprojCandidates(files, iosAppDir);
  final parsed = {for (final c in candidates) c: _parsePbxproj(files, c)};
  final path = candidates
      .where((c) => parsed[c]?.applicationTarget != null)
      .firstOrNull;
  final project = parsed[path];
  final target = project?.applicationTarget;
  if (candidates.isNotEmpty && parsed.values.every((v) => v == null)) {
    warnings.add(
      'Could not parse ${candidates.join(', ')}; scanning $iosAppDir for '
      'Swift sources instead.',
    );
  }
  if (project != null && target != null) {
    final listed = {
      ...project.buildPhaseFiles(target, 'PBXSourcesBuildPhase'),
      ...project.synchronizedFiles(target, fileSystem: files),
    }.where((f) => p.extension(f) == '.swift');
    final present = [
      for (final f in listed)
        if (files.file(f).existsSync()) f,
    ]..sort();
    final missing = listed.where((f) => !present.contains(f)).toList();
    if (missing.isNotEmpty) {
      warnings.add(
        'Swift sources of the iOS app target are missing: '
        '${missing.join(', ')}.',
      );
    }
    if (present.isNotEmpty) {
      return (sources: present, fromProject: true, warnings: warnings);
    }
    warnings.add(
      'The iOS app target in $path lists no Swift sources; scanning '
      '$iosAppDir instead.',
    );
  }
  return (
    sources: swiftHostSources(files, iosAppDir),
    fromProject: false,
    warnings: warnings,
  );
}

List<String> _pbxprojCandidates(
  HostFileSystemInterface files,
  String iosAppDir,
) {
  final dir = files.directory(iosAppDir);
  if (!dir.existsSync()) return const [];
  return [
    for (final d in dir.listSync().whereType<Directory>())
      if (d.path.endsWith('.xcodeproj') &&
          files.file(p.join(d.path, 'project.pbxproj')).existsSync())
        p.join(d.path, 'project.pbxproj'),
  ]..sort();
}

final _pbxprojCache = <String, (String, PbxProject?)>{};

PbxProject? _parsePbxproj(HostFileSystemInterface files, String path) {
  final String content;
  try {
    content = files.file(path).readAsStringSync();
  } on FileSystemException {
    return null;
  }
  final cached = _pbxprojCache[path];
  if (cached != null && cached.$1 == content) return cached.$2;
  PbxProject? project;
  try {
    project = PbxProject.parse(
      content,
      projectDirectory: p.dirname(p.dirname(path)),
    );
  } on FormatException {
    project = null;
  }
  _pbxprojCache[path] = (content, project);
  return project;
}
