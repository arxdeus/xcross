// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:xcross/src/shared/swiftpm/artifact_filesystem.dart';
import 'package:xcross/src/target/shared/swiftpm/swiftpm_target_policy.dart';

@internal
final class SwiftPmBinaryLayout<T extends PlatformHostInterface> {
  SwiftPmBinaryLayout({
    required this.artifactFileSystem,
    required this.targetPolicy,
  });
  final SwiftPmArtifactFileSystem artifactFileSystem;
  final SwiftPmTargetPolicy<T> targetPolicy;

  /// Framework slices in the resolved graph, excluding stale downloads and
  /// libraries for other destinations.
  Future<Set<String>> resolvedFrameworkPaths(String scratch) async {
    final state = artifactFileSystem.file(
      p.join(scratch, 'workspace-state.json'),
    );
    if (!state.existsSync()) return const {};
    final Object? decoded;
    try {
      decoded = jsonDecode(await state.readAsString());
    } on FormatException {
      return const {};
    }
    final artifacts = switch (decoded) {
      {'object': {'artifacts': final List<Object?> items}} => items,
      _ => const <Object?>[],
    };
    final paths = <String>{};
    for (final entry in artifacts) {
      if (entry is! Map<String, Object?>) continue;
      final path = entry['path'];
      if (path is! String || !path.endsWith('.xcframework')) continue;
      final bundle = artifactFileSystem.directory(path);
      // SwiftPM records alternate products too. Publishing their differently
      // named modules together can make conditional umbrella imports cyclic.
      final name = p.basenameWithoutExtension(path);
      if (entry['targetName'] case final String target when target != name) {
        continue;
      }
      for (final id in libraryIdentifiers(bundle)) {
        if (id.isEmpty || id == '.' || id == '..' || p.basename(id) != id) {
          continue;
        }
        final slicePath = p.join(path, id);
        final framework = p.join(slicePath, '$name.framework');
        if (artifactFileSystem.directory(framework).existsSync()) {
          paths.add(artifactFileSystem.processPath(slicePath));
          break;
        }
      }
    }
    return paths;
  }

  Set<String> libraryIdentifiers(Directory artifact) {
    final fallback = {
      for (final id in targetPolicy.xcframeworkSliceIdentifiers)
        if (artifactFileSystem
            .directory(p.join(artifact.path, id))
            .existsSync())
          id,
    };
    final info = artifactFileSystem.file(p.join(artifact.path, 'Info.plist'));
    try {
      final plist = PropertyListSerialization.propertyListWithString(
        info.readAsStringSync(),
      );
      if (plist is! Map || plist['AvailableLibraries'] is! List) {
        return fallback;
      }
      return {
        for (final library in plist['AvailableLibraries'] as List)
          if (library is Map &&
              library['SupportedPlatform'] == 'ios' &&
              targetPolicy.matchesLibraryVariant(
                library['SupportedPlatformVariant'] as String?,
              ) &&
              library['SupportedArchitectures'] is List &&
              (library['SupportedArchitectures'] as List).contains('arm64') &&
              library['LibraryIdentifier'] is String)
            library['LibraryIdentifier'] as String,
      };
    } on Object {
      return fallback;
    }
  }

  Future<bool> hasCompleteSwiftPmArtifact(Directory artifact) async {
    final info = artifactFileSystem.file(p.join(artifact.path, 'Info.plist'));
    if (!info.existsSync()) return false;
    try {
      final value = PropertyListSerialization.propertyListWithString(
        await info.readAsString(),
      );
      if (value is! Map) return false;
      final libraries = value['AvailableLibraries'];
      if (libraries is! List) return false;
      for (final value in libraries) {
        if (value is! Map ||
            value['SupportedPlatform'] != 'ios' ||
            !targetPolicy.matchesLibraryVariant(
              value['SupportedPlatformVariant'] as String?,
            )) {
          continue;
        }
        final architectures = value['SupportedArchitectures'];
        final identifier = value['LibraryIdentifier'];
        final libraryPath = value['LibraryPath'];
        if (architectures is! List ||
            !architectures.contains('arm64') ||
            identifier is! String ||
            identifier.isEmpty ||
            libraryPath is! String ||
            libraryPath.isEmpty) {
          continue;
        }
        if (artifactFileSystem.typeSync(
              p.join(artifact.path, identifier, libraryPath),
            ) !=
            FileSystemEntityType.notFound) {
          return true;
        }
      }
    } on Object {
      return false;
    }
    return false;
  }
}
