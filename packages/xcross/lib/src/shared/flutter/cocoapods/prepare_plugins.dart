// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/flutter/build/ios_plugins.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_package.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_resolver.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_resources.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_spec.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_spec_parser.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/swiftpm_workspace.dart';

/// Inputs to the existing SwiftPM staging, fingerprinting and registration
/// pipeline. Resources are read from their original locations even on a hit.
@internal
final class PreparedPlugins {
  const PreparedPlugins(this.plugins, this.resources);

  final List<IosPlugin> plugins;
  final PodResources resources;

  SwiftPmBuildResult withResources(SwiftPmBuildResult result) {
    if (resources.bundles.isEmpty && resources.resources.isEmpty) return result;
    return SwiftPmBuildResult(
      libraryPath: result.libraryPath,
      dylibPaths: result.dylibPaths,
      modulesDir: result.modulesDir,
      staticLinkArguments: result.staticLinkArguments,
      dynamicProducts: result.dynamicProducts,
      frameworkPaths: result.frameworkPaths,
      moduleMapFiles: result.moduleMapFiles,
      resourceBundles: [...result.resourceBundles, ...resources.bundles],
      resourceBundlePaths: [
        ...result.resourceBundlePaths,
        for (final bundle in resources.bundles) bundle.bundlePath,
      ],
      podResources: resources.resources,
    );
  }
}

/// Generate one package per pod. All consumers of a transitive pod must refer
/// to the same package identity, including when another Flutter plugin already
/// provides that dependency via its original SwiftPM manifest.
@internal
Future<PreparedPlugins> preparePlugins({
  required List<IosPlugin> plugins,
  required String projectRoot,
  required SwiftPmWorkspace workspace,
  required HostFileSystemInterface fileSystem,
  required http.Client Function() createHttpClient,
}) async {
  final swift = <String, IosPlugin>{};
  final local = <String, PodInput>{};
  final sources = <String, ({String text, String path})>{};
  final names = <String, String>{};
  for (final plugin in plugins) {
    if (plugin.usesSwiftPackageManager) {
      swift[plugin.name] = plugin;
    } else if (plugin.usesCocoaPods) {
      final file = fileSystem.file(plugin.podspecPath);
      final text = await file.readAsString();
      final spec = parsePodSpec(text, path: file.path);
      if (sources.containsKey(spec.name)) {
        throw FlutterBuildError('Duplicate local pod provider: ${spec.name}');
      }
      sources[spec.name] = (text: text, path: file.path);
      local[plugin.name] = (spec: spec, root: p.dirname(plugin.podspecPath));
      names[spec.name] = plugin.name;
    }
  }
  if (local.isEmpty) {
    return PreparedPlugins(swift.values.toList(), const PodResources([], []));
  }
  for (final pod in await resolvePodDependencies(
    createHttpClient: createHttpClient,
    fileSystem: fileSystem,
    projectRoot: projectRoot,
    cacheRoot: workspace.cacheRoot,
    pods: local.values.toList(),
    pluginNames: swift.keys.toSet(),
    localSpecs: sources,
    aliases: {
      for (final entry in local.entries) entry.key: entry.value.spec.name,
    },
  )) {
    local[names[pod.spec.name] ?? pod.spec.name] = pod;
  }

  final directory = fileSystem.directory(p.join(workspace.root, 'pods'));
  if (directory.existsSync()) await directory.delete(recursive: true);
  final provided = {for (final plugin in plugins) plugin.name: plugin};
  final identities = {
    'flutterframework',
    'flutterpluginsgenerated',
    for (final name in swift.keys) name.toLowerCase(),
  };
  for (final MapEntry(key: name, value: pod) in local.entries) {
    if (!RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_.+-]*$').hasMatch(name) ||
        name.endsWith('.') ||
        !identities.add(name.toLowerCase())) {
      throw FlutterBuildError(
        'Invalid or duplicate CocoaPods package name: $name',
      );
    }
    final original = provided[name];
    final platform = original?.platformDirectoryName ?? 'ios';
    final root = p.join(workspace.root, 'pods', name);
    final destination = p.join(root, platform, name);
    final dependencies = <String>{};
    for (final dependency in pod.spec.dependencies.keys) {
      final base = dependency.split('/').first;
      if (base == 'Flutter' || base == pod.spec.name) continue;
      final package = swift.containsKey(base) ? base : names[base] ?? base;
      if (!local.containsKey(package) && !swift.containsKey(package)) {
        throw FlutterBuildError(
          'Pod $name has an unresolved dependency: $dependency',
        );
      }
      dependencies.add(package);
    }
    await writePodPackage(
      fileSystem: fileSystem,
      pod: pod,
      packageName: name,
      destination: destination,
      dependencyPackages: dependencies.toList(),
      pluginClass: original?.pluginClassIos,
    );
    swift[name] = IosPlugin(
      fileSystem: fileSystem,
      name: name,
      packageRoot: original?.packageRoot ?? root,
      sharedDarwinSource: original?.sharedDarwinSource ?? false,
      generatedPackage: destination,
      podModule: pod.spec.module,
    );
  }
  // Preserve Flutter's registration order even when systems are mixed.
  return PreparedPlugins([
    for (final name in provided.keys) ?swift[name],
    for (final name in local.keys)
      if (!provided.containsKey(name)) swift[name]!,
  ], podResources(fileSystem, local.values.toList()));
}
