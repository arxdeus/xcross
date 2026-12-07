// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/swiftpm/artifact_filesystem.dart';
import 'package:xcross/src/shared/swiftpm/errors.dart';

@internal
final class SwiftPmCheckoutContainment {
  const SwiftPmCheckoutContainment(this.fileSystem);
  final SwiftPmArtifactFileSystem fileSystem;

  void validateDestination(String root, String destination) {
    if (!p.isWithin(root, destination)) {
      throw SwiftPmError(
        'Symlink destination escapes SwiftPM checkout: $destination',
        isSecurityFailure: true,
      );
    }
    validateTarget(root, p.dirname(destination));
    final destinationExists =
        fileSystem.directory(destination).existsSync() ||
        fileSystem.file(destination).existsSync();
    if (destinationExists) {
      validateTarget(root, destination);
    }
  }

  void validateTarget(String root, String target) {
    final isContained = p.equals(root, target) || p.isWithin(root, target);
    if (!isContained) {
      throw SwiftPmError(
        'Symlink target escapes SwiftPM checkout: $target',
        isSecurityFailure: true,
      );
    }
    _validateComponents(root, root, p.split(p.relative(target, from: root)));
  }

  void validateLinkTarget(
    String root,
    String link,
    String target, {
    Map<String, String> indexedTargets = const {},
  }) {
    if (p.isAbsolute(target)) {
      throw SwiftPmError(
        'Absolute symlink target in SwiftPM checkout: $target',
        isSecurityFailure: true,
      );
    }
    final parent = p.dirname(link);
    validateTarget(root, parent);
    final resolvedParent = _validateComponents(
      root,
      root,
      p.split(p.relative(parent, from: root)),
      indexedTargets: indexedTargets,
    );
    _validateComponents(
      root,
      resolvedParent,
      p.split(target),
      indexedTargets: indexedTargets,
    );
  }

  String _validateComponents(
    String root,
    String start,
    Iterable<String> components, {
    Map<String, String> indexedTargets = const {},
  }) {
    final canonicalRoot = fileSystem.directory(root).resolveSymbolicLinksSync();
    final activeLinks = <String>{};
    var hops = 0;
    Never reject(String path) => throw SwiftPmError(
      'Symlink path escapes SwiftPM checkout or cycles: $path',
      isSecurityFailure: true,
    );
    void contained(String path) {
      if (!p.equals(root, path) && !p.isWithin(root, path)) reject(path);
    }

    String walk(String start, Iterable<String> components) {
      var current = start;
      for (final component in components) {
        if (component == '.' || component.isEmpty) continue;
        current = p.normalize(p.join(current, component));
        contained(current);
        final type = fileSystem.typeSync(current, followLinks: false);
        if (indexedTargets.containsKey(current) ||
            type == FileSystemEntityType.link) {
          if (++hops > 256 || !activeLinks.add(current)) reject(current);
          final link = current;
          final destination =
              indexedTargets[link] ?? fileSystem.link(link).targetSync();
          if (p.isAbsolute(destination)) {
            if (!destination.startsWith('$root${p.separator}')) {
              if (!p.equals(root, destination)) reject(destination);
            }
            current = walk(
              root,
              p.equals(root, destination)
                  ? const <String>[]
                  : p.split(destination.substring(root.length + 1)),
            );
          } else {
            current = walk(p.dirname(link), p.split(destination));
          }
          activeLinks.remove(link);
        } else if (type != FileSystemEntityType.notFound) {
          final canonical = fileSystem
              .directory(current)
              .resolveSymbolicLinksSync();
          if (!p.equals(canonicalRoot, canonical) &&
              !p.isWithin(canonicalRoot, canonical)) {
            reject(current);
          }
          current = p.normalize(
            p.join(root, p.relative(canonical, from: canonicalRoot)),
          );
        }
      }
      return current;
    }

    contained(start);
    return walk(start, components);
  }
}
