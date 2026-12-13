// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/cocoapods/pod_resources.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_files.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_spec.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';

@internal
final class PodResources {
  const PodResources(this.bundles, this.resources);
  final List<SwiftPmResourceBundle> bundles;
  final List<SwiftPmBundleResource> resources;
}

void _validateName(String name) {
  if (name.trim().isEmpty ||
      name == '.' ||
      name == '..' ||
      name.endsWith('.') ||
      name.endsWith(' ') ||
      name.contains(RegExp(r'[\\/:\x00-\x1f]'))) {
    throw FlutterBuildError('Invalid CocoaPods resource name: $name');
  }
}

void _claim(Set<String> occupied, String name) {
  if (!occupied.add(name.toLowerCase())) {
    throw FlutterBuildError('CocoaPods resource collision: $name');
  }
}

@internal
PodResources podResources(
  HostFileSystemInterface fileSystem,
  List<PodInput> pods,
) {
  final bundles = <SwiftPmResourceBundle>[];
  final resources = <SwiftPmBundleResource>[];
  final app = {...reservedPodResourceNames};
  for (final (:root, :spec) in pods) {
    List<SwiftPmBundleResource> collect(
      List<String> patterns,
      Set<String> occupied,
    ) {
      final result = <SwiftPmBundleResource>[];
      for (final path in podFiles(
        fileSystem,
        root,
        patterns,
        exclude: spec.excludeFiles,
        includeDirectories: true,
      )) {
        final parts = p.split(path);
        for (final part in parts) {
          _validateName(part);
        }
        // Opaque resource directories bypass podFiles' recursive link filter.
        final directory = fileSystem.directory(p.join(root, path));
        if (directory.existsSync()) {
          for (final entity in directory.listSync(
            recursive: true,
            followLinks: false,
          )) {
            if (entity is Link) {
              throw FlutterBuildError(
                'Link in CocoaPods resource: ${entity.path}',
              );
            }
            _validateName(p.basename(entity.path));
          }
        }
        final parent = p.basename(p.dirname(path));
        final relative = parent.toLowerCase().endsWith('.lproj')
            ? p.join(parent, parts.last)
            : parts.last;
        _claim(occupied, relative);
        if (relative.toLowerCase().endsWith('.xib')) {
          _claim(occupied, p.setExtension(relative, '.nib'));
        }
        result.add(
          SwiftPmBundleResource(source: p.join(root, path), relative: relative),
        );
      }
      return result;
    }

    resources.addAll(collect(spec.resources, app));
    for (final entry in spec.resourceBundles.entries) {
      _validateName(entry.key);
      final name = '${entry.key}.bundle';
      _claim(app, name);
      // The embedder also copies generated files from an existing product.
      // A pod has no built product, only the declared sources.
      final product = p.join(root, '.xcross-pod-products', name);
      if (fileSystem.directory(product).existsSync()) {
        throw FlutterBuildError('Unexpected CocoaPods product: $product');
      }
      bundles.add(
        SwiftPmResourceBundle(
          bundlePath: product,
          packageIdentity: entry.key,
          targetName: spec.module,
          minimumOsVersion: spec.deploymentTarget,
          resources: collect(entry.value, {
            'info.plist',
            '_codesignature',
            'assets.car',
          }),
        ),
      );
    }
  }
  return PodResources(bundles, resources);
}
